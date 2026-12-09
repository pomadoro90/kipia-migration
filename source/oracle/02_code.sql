-- =====================================================================
--  Источник: Oracle — хранимый код схемы KIPIA (PL/SQL)
--  Объекты, на которых демонстрируется конвертация в PL/pgSQL:
--    триггеры «последовательность + триггер», проверка подтипов,
--    триггер тревог, пакет с переменной состояния и автономной
--    транзакцией, CONNECT BY, KEEP DENSE_RANK, MERGE,
--    материализованное представление, синоним.
--    Персонал и склад: триггер аудита :OLD/:NEW, триггер уровня оператора
--    (обход «мутирующей таблицы»), REF CURSOR, MERGE, RETURNING INTO,
--    LISTAGG, OUTER APPLY, FETCH FIRST.
--  Запуск: sqlplus kipia/Kipia_2026@//localhost:1521/FREEPDB1 @02_code.sql
-- =====================================================================
SET DEFINE OFF
WHENEVER SQLERROR EXIT SQL.SQLCODE

-- ---------------------------------------------------------------------
-- 1. Генерация ключей «по-старому»
-- ---------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_org_unit_bi
BEFORE INSERT ON org_unit
FOR EACH ROW
WHEN (new.org_unit_id IS NULL)
BEGIN
    :new.org_unit_id := seq_org_unit.NEXTVAL;
END;
/

CREATE OR REPLACE TRIGGER trg_facility_bi
BEFORE INSERT ON facility
FOR EACH ROW
WHEN (new.facility_id IS NULL)
BEGIN
    :new.facility_id := seq_facility.NEXTVAL;
END;
/

-- ---------------------------------------------------------------------
-- 2. Согласованность подтипов: sensor только для модели-СИ,
--    valve только для модели-арматуры (ограничение предметной области,
--    которое нельзя выразить внешним ключом без избыточного столбца)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_sensor_subtype
BEFORE INSERT OR UPDATE OF equipment_id ON sensor
FOR EACH ROW
DECLARE
    v_cnt PLS_INTEGER;
BEGIN
    SELECT COUNT(*)
      INTO v_cnt
      FROM equipment e
      JOIN sensor_model sm ON sm.model_id = e.model_id
     WHERE e.equipment_id = :new.equipment_id;
    IF v_cnt = 0 THEN
        RAISE_APPLICATION_ERROR(-20010,
            'Оборудование ' || :new.equipment_id || ' не является средством измерения');
    END IF;
END;
/

CREATE OR REPLACE TRIGGER trg_valve_subtype
BEFORE INSERT OR UPDATE OF equipment_id ON valve
FOR EACH ROW
DECLARE
    v_cnt PLS_INTEGER;
BEGIN
    SELECT COUNT(*)
      INTO v_cnt
      FROM equipment e
      JOIN valve_model vm ON vm.model_id = e.model_id
     WHERE e.equipment_id = :new.equipment_id;
    IF v_cnt = 0 THEN
        RAISE_APPLICATION_ERROR(-20011,
            'Оборудование ' || :new.equipment_id || ' не является арматурой');
    END IF;
END;
/

-- ---------------------------------------------------------------------
-- 3. Тревоги по уставкам.
--    Выход за уставку открывает тревогу (если открытой нет или открыта
--    тревога другого вида), возврат в норму закрывает открытую.
--    Генератор данных использует ровно этот же алгоритм.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_measurement_alarm
AFTER INSERT ON measurement
FOR EACH ROW
DECLARE
    v_low   sensor.setpoint_low%TYPE;
    v_high  sensor.setpoint_high%TYPE;
    v_kind  alarm_event.alarm_kind%TYPE;
    v_open_kind alarm_event.alarm_kind%TYPE;
    v_open_at   alarm_event.raised_at%TYPE;
BEGIN
    SELECT setpoint_low, setpoint_high
      INTO v_low, v_high
      FROM sensor
     WHERE equipment_id = :new.sensor_id;

    v_kind := CASE
                WHEN v_low  IS NOT NULL AND :new.meas_value < v_low  THEN 'LO'
                WHEN v_high IS NOT NULL AND :new.meas_value > v_high THEN 'HI'
              END;

    BEGIN
        SELECT alarm_kind, raised_at
          INTO v_open_kind, v_open_at
          FROM alarm_event
         WHERE sensor_id = :new.sensor_id
           AND cleared_at IS NULL;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            v_open_kind := NULL;
    END;

    IF v_open_kind IS NOT NULL AND (v_kind IS NULL OR v_kind <> v_open_kind) THEN
        UPDATE alarm_event
           SET cleared_at = :new.measured_at
         WHERE sensor_id = :new.sensor_id
           AND raised_at = v_open_at;
    END IF;

    IF v_kind IS NOT NULL AND (v_open_kind IS NULL OR v_kind <> v_open_kind) THEN
        INSERT INTO alarm_event (sensor_id, raised_at, alarm_kind)
        VALUES (:new.sensor_id, :new.measured_at, v_kind);
    END IF;
END;
/

-- ---------------------------------------------------------------------
-- 4. Пакет обслуживания
-- ---------------------------------------------------------------------
CREATE OR REPLACE PACKAGE pkg_maintenance AS
    -- переменная состояния пакета (живёт в рамках сессии)
    g_last_order_id maint_order.order_id%TYPE;

    FUNCTION create_order(
        p_equipment_id   IN maint_order.equipment_id%TYPE,
        p_maint_type     IN maint_order.maint_type_code%TYPE,
        p_planned_start  IN DATE,
        p_duration_hours IN NUMBER,
        p_tasks          IN SYS.ODCIVARCHAR2LIST DEFAULT NULL
    ) RETURN maint_order.order_id%TYPE;

    PROCEDURE start_order (p_order_id IN NUMBER, p_at IN TIMESTAMP WITH TIME ZONE DEFAULT SYSTIMESTAMP);
    PROCEDURE complete_task(p_order_id IN NUMBER, p_line_no IN NUMBER);
    PROCEDURE close_order (p_order_id IN NUMBER, p_at IN TIMESTAMP WITH TIME ZONE DEFAULT SYSTIMESTAMP);
    PROCEDURE set_status  (p_equipment_id IN NUMBER, p_status IN VARCHAR2, p_from IN TIMESTAMP DEFAULT SYSTIMESTAMP);

    FUNCTION last_order_id RETURN NUMBER;
    FUNCTION next_calibration_date(p_sensor_id IN NUMBER) RETURN DATE;
    FUNCTION sensor_health(p_sensor_id IN NUMBER, p_from IN TIMESTAMP, p_to IN TIMESTAMP) RETURN NUMBER;

    PROCEDURE log_error(p_source IN VARCHAR2, p_message IN VARCHAR2);
END pkg_maintenance;
/

CREATE OR REPLACE PACKAGE BODY pkg_maintenance AS

    PROCEDURE log_error(p_source IN VARCHAR2, p_message IN VARCHAR2) IS
        PRAGMA AUTONOMOUS_TRANSACTION;   -- запись в журнал переживёт ROLLBACK вызывающей транзакции
    BEGIN
        INSERT INTO error_log (source_name, message)
        VALUES (SUBSTR(p_source, 1, 128), SUBSTR(p_message, 1, 4000));
        COMMIT;
    END log_error;

    FUNCTION create_order(
        p_equipment_id   IN maint_order.equipment_id%TYPE,
        p_maint_type     IN maint_order.maint_type_code%TYPE,
        p_planned_start  IN DATE,
        p_duration_hours IN NUMBER,
        p_tasks          IN SYS.ODCIVARCHAR2LIST DEFAULT NULL
    ) RETURN maint_order.order_id%TYPE IS
        v_id maint_order.order_id%TYPE;
    BEGIN
        INSERT INTO maint_order (order_no, equipment_id, maint_type_code, planned_start, planned_duration)
        VALUES ('TMP-' || SUBSTR(RAWTOHEX(SYS_GUID()), 1, 16), p_equipment_id, p_maint_type, p_planned_start,
                NUMTODSINTERVAL(p_duration_hours, 'HOUR'))
        RETURNING order_id INTO v_id;

        UPDATE maint_order
           SET order_no = p_maint_type || '-' || TO_CHAR(p_planned_start, 'YYYY') || '-' || LPAD(v_id, 6, '0')
         WHERE order_id = v_id;

        IF p_tasks IS NOT NULL THEN
            FOR i IN 1 .. p_tasks.COUNT LOOP
                INSERT INTO maint_task (order_id, line_no, task_text) VALUES (v_id, i, p_tasks(i));
            END LOOP;
        END IF;

        g_last_order_id := v_id;
        RETURN v_id;
    EXCEPTION
        WHEN OTHERS THEN
            log_error('pkg_maintenance.create_order', SQLERRM);
            RAISE;
    END create_order;

    PROCEDURE start_order(p_order_id IN NUMBER, p_at IN TIMESTAMP WITH TIME ZONE DEFAULT SYSTIMESTAMP) IS
    BEGIN
        UPDATE maint_order
           SET order_status = 'IN_WORK', actual_start = p_at
         WHERE order_id = p_order_id
           AND order_status = 'PLANNED';
        IF SQL%ROWCOUNT = 0 THEN
            RAISE_APPLICATION_ERROR(-20001, 'Наряд ' || p_order_id || ' не найден или уже начат');
        END IF;
    END start_order;

    PROCEDURE complete_task(p_order_id IN NUMBER, p_line_no IN NUMBER) IS
    BEGIN
        UPDATE maint_task SET done_flag = 1
         WHERE order_id = p_order_id AND line_no = p_line_no;
        IF SQL%ROWCOUNT = 0 THEN
            RAISE NO_DATA_FOUND;
        END IF;
    END complete_task;

    PROCEDURE close_order(p_order_id IN NUMBER, p_at IN TIMESTAMP WITH TIME ZONE DEFAULT SYSTIMESTAMP) IS
        v_open PLS_INTEGER;
    BEGIN
        SELECT COUNT(*) INTO v_open
          FROM maint_task
         WHERE order_id = p_order_id AND done_flag = 0;
        IF v_open > 0 THEN
            RAISE_APPLICATION_ERROR(-20002, 'В наряде ' || p_order_id || ' не выполнено работ: ' || v_open);
        END IF;

        UPDATE maint_order
           SET order_status = 'DONE', actual_end = p_at
         WHERE order_id = p_order_id
           AND order_status = 'IN_WORK';
        IF SQL%ROWCOUNT = 0 THEN
            RAISE_APPLICATION_ERROR(-20003, 'Наряд ' || p_order_id || ' не в работе');
        END IF;
    EXCEPTION
        WHEN OTHERS THEN
            log_error('pkg_maintenance.close_order', SQLERRM);
            RAISE;
    END close_order;

    -- MERGE: вставить новый статус или исправить статус с тем же моментом начала
    PROCEDURE set_status(p_equipment_id IN NUMBER, p_status IN VARCHAR2, p_from IN TIMESTAMP DEFAULT SYSTIMESTAMP) IS
    BEGIN
        MERGE INTO equip_status_hist h
        USING (SELECT p_equipment_id AS equipment_id,
                      CAST(p_from AS TIMESTAMP(0)) AS valid_from,
                      p_status AS status_code
                 FROM dual) s
           ON (h.equipment_id = s.equipment_id AND h.valid_from = s.valid_from)
        WHEN MATCHED THEN
            UPDATE SET h.status_code = s.status_code
        WHEN NOT MATCHED THEN
            INSERT (equipment_id, valid_from, status_code)
            VALUES (s.equipment_id, s.valid_from, s.status_code);
    END set_status;

    FUNCTION last_order_id RETURN NUMBER IS
    BEGIN
        RETURN g_last_order_id;
    END last_order_id;

    -- Производная величина: не хранится, а вычисляется
    FUNCTION next_calibration_date(p_sensor_id IN NUMBER) RETURN DATE IS
        v_last     DATE;
        v_interval sensor_model.calib_interval_months%TYPE;
        v_install  equipment.installed_on%TYPE;
    BEGIN
        SELECT sm.calib_interval_months, e.installed_on
          INTO v_interval, v_install
          FROM sensor s
          JOIN equipment e     ON e.equipment_id = s.equipment_id
          JOIN sensor_model sm ON sm.model_id    = e.model_id
         WHERE s.equipment_id = p_sensor_id;

        SELECT MAX(calibrated_on) INTO v_last
          FROM calibration
         WHERE sensor_id = p_sensor_id AND result = 'P';

        RETURN ADD_MONTHS(TRUNC(NVL(v_last, v_install)), v_interval);
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RETURN NULL;
    END next_calibration_date;

    FUNCTION sensor_health(p_sensor_id IN NUMBER, p_from IN TIMESTAMP, p_to IN TIMESTAMP) RETURN NUMBER IS
        v_share NUMBER;
    BEGIN
        SELECT ROUND(AVG(DECODE(quality, 'G', 1, 0)) * 100, 2)
          INTO v_share
          FROM measurement
         WHERE sensor_id = p_sensor_id
           AND measured_at >= p_from AND measured_at < p_to;
        RETURN v_share;   -- NULL, если измерений нет
    END sensor_health;

END pkg_maintenance;
/

-- ---------------------------------------------------------------------
-- 5. Представления
-- ---------------------------------------------------------------------
-- Иерархия подразделений: CONNECT BY -> WITH RECURSIVE в PostgreSQL
CREATE OR REPLACE VIEW v_org_tree AS
SELECT org_unit_id,
       parent_id,
       unit_code,
       unit_name,
       LEVEL                                         AS depth,
       SYS_CONNECT_BY_PATH(unit_code, '/')           AS path,
       CONNECT_BY_ROOT unit_code                     AS root_code,
       CONNECT_BY_ISLEAF                             AS is_leaf
  FROM org_unit
 START WITH parent_id IS NULL
CONNECT BY PRIOR org_unit_id = parent_id
 ORDER SIBLINGS BY unit_code;

-- Текущий статус: последняя запись истории (KEEP DENSE_RANK LAST)
CREATE OR REPLACE VIEW v_equipment_current AS
SELECT e.equipment_id,
       e.serial_no,
       m.model_name,
       mf.manufacturer_name,
       t.type_name,
       f.facility_code,
       h.status_code AS current_status,
       h.valid_from  AS status_since
  FROM equipment e
  JOIN equipment_model m ON m.model_id = e.model_id
  JOIN manufacturer mf   ON mf.manufacturer_id = m.manufacturer_id
  JOIN equipment_type t  ON t.equipment_type_id = m.equipment_type_id
  JOIN facility f        ON f.facility_id = e.facility_id
  LEFT JOIN (SELECT equipment_id,
                    MAX(status_code) KEEP (DENSE_RANK LAST ORDER BY valid_from) AS status_code,
                    MAX(valid_from) AS valid_from
               FROM equip_status_hist
              GROUP BY equipment_id) h
         ON h.equipment_id = e.equipment_id;

-- Поверки к сроку: дата следующей поверки вычисляется
CREATE OR REPLACE VIEW v_calibration_due AS
SELECT s.equipment_id AS sensor_id,
       s.tag,
       sm.calib_interval_months,
       lc.last_calibrated_on,
       ADD_MONTHS(TRUNC(NVL(lc.last_calibrated_on, e.installed_on)), sm.calib_interval_months) AS next_due_on,
       DECODE(SIGN(ADD_MONTHS(TRUNC(NVL(lc.last_calibrated_on, e.installed_on)), sm.calib_interval_months) - TRUNC(SYSDATE)),
              -1, 'OVERDUE', 0, 'TODAY', 'OK') AS due_state
  FROM sensor s
  JOIN equipment e     ON e.equipment_id = s.equipment_id
  JOIN sensor_model sm ON sm.model_id = e.model_id
  LEFT JOIN (SELECT sensor_id, MAX(calibrated_on) AS last_calibrated_on
               FROM calibration
              WHERE result = 'P'
              GROUP BY sensor_id) lc
         ON lc.sensor_id = s.equipment_id;

-- Суточная статистика (обновляется по требованию)
CREATE MATERIALIZED VIEW mv_sensor_daily
BUILD DEFERRED
REFRESH COMPLETE ON DEMAND
AS
SELECT sensor_id,
       TRUNC(measured_at)                      AS meas_day,
       COUNT(*)                                AS n,
       MIN(meas_value)                         AS v_min,
       MAX(meas_value)                         AS v_max,
       AVG(meas_value)                         AS v_avg,
       SUM(CASE WHEN quality = 'G' THEN 1 ELSE 0 END) AS n_good
  FROM measurement
 GROUP BY sensor_id, TRUNC(measured_at);

-- Синоним (в PostgreSQL — представление или search_path)
CREATE OR REPLACE SYNONYM meas FOR measurement;

-- =====================================================================
-- Часть II. Персонал и склад
-- =====================================================================
-- ---------------------------------------------------------------------
-- 6. Аудит остатков: строчный триггер на три события, :OLD / :NEW
-- ---------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_stock_audit
AFTER INSERT OR UPDATE OF quantity OR DELETE ON stock
FOR EACH ROW
BEGIN
    IF INSERTING THEN
        INSERT INTO stock_audit (warehouse_id, part_id, old_qty, new_qty)
        VALUES (:new.warehouse_id, :new.part_id, NULL, :new.quantity);
    ELSIF DELETING THEN
        INSERT INTO stock_audit (warehouse_id, part_id, old_qty, new_qty)
        VALUES (:old.warehouse_id, :old.part_id, :old.quantity, NULL);
    ELSIF :new.quantity <> :old.quantity THEN
        INSERT INTO stock_audit (warehouse_id, part_id, old_qty, new_qty)
        VALUES (:new.warehouse_id, :new.part_id, :old.quantity, :new.quantity);
    END IF;
END;
/

-- ---------------------------------------------------------------------
-- 7. Периоды отсутствия одного сотрудника не пересекаются.
--    Строчный триггер не может читать изменяемую таблицу (ORA-04091,
--    «мутирующая таблица»), поэтому проверка — в триггере уровня оператора.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_absence_no_overlap
AFTER INSERT OR UPDATE ON employee_absence
DECLARE
    v_cnt PLS_INTEGER;
BEGIN
    SELECT COUNT(*)
      INTO v_cnt
      FROM employee_absence a
      JOIN employee_absence b
        ON b.employee_id = a.employee_id
       AND b.absence_id > a.absence_id
       AND a.starts_at < b.ends_at
       AND b.starts_at < a.ends_at;
    IF v_cnt > 0 THEN
        RAISE_APPLICATION_ERROR(-20101, 'Периоды отсутствия сотрудника пересекаются');
    END IF;
END;
/

-- ---------------------------------------------------------------------
-- 8. Функции и процедуры персонала и склада
-- ---------------------------------------------------------------------
-- Полных лет на дату
CREATE OR REPLACE FUNCTION fn_employee_age(p_birth_date IN DATE, p_on_date IN DATE)
RETURN NUMBER DETERMINISTIC IS
BEGIN
    RETURN TRUNC(MONTHS_BETWEEN(p_on_date, p_birth_date) / 12);
END fn_employee_age;
/

-- Допуски сотрудника с признаком действия: набор строк через REF CURSOR
CREATE OR REPLACE FUNCTION employee_qualifications(p_employee_id IN VARCHAR2, p_on_date IN DATE)
RETURN SYS_REFCURSOR IS
    c SYS_REFCURSOR;
BEGIN
    OPEN c FOR
        SELECT q.qualification_code, q.qualification_name, eq.issued_on, eq.expires_on, eq.certificate_no,
               CASE WHEN p_on_date BETWEEN eq.issued_on AND eq.expires_on THEN 1 ELSE 0 END AS is_valid
          FROM employee_qualification eq
          JOIN qualification q ON q.qualification_code = eq.qualification_code
         WHERE eq.employee_id = p_employee_id;
    RETURN c;
END employee_qualifications;
/

-- Дефицит на складах: REF CURSOR + FETCH FIRST
CREATE OR REPLACE PROCEDURE stock_report(
    p_warehouse_code IN  VARCHAR2 DEFAULT NULL,
    p_top            IN  NUMBER   DEFAULT 50,
    p_result         OUT SYS_REFCURSOR) IS
BEGIN
    OPEN p_result FOR
        SELECT w.warehouse_code, p.part_no, p.part_name, s.quantity, s.min_quantity,
               s.min_quantity - s.quantity AS shortage
          FROM stock s
          JOIN warehouse w  ON w.warehouse_id = s.warehouse_id
          JOIN spare_part p ON p.part_id = s.part_id
         WHERE s.quantity < s.min_quantity
           AND (p_warehouse_code IS NULL OR w.warehouse_code = p_warehouse_code)
         ORDER BY shortage DESC, w.warehouse_code, p.part_no
         FETCH FIRST p_top ROWS ONLY;
END stock_report;
/

-- Приёмка заказа: блокировка (FOR UPDATE), MERGE в остатки
CREATE OR REPLACE PROCEDURE receive_purchase_order(
    p_po_no    IN  VARCHAR2,
    p_inserted OUT NUMBER,
    p_updated  OUT NUMBER) IS
    v_po_id   purchase_order.purchase_order_id%TYPE;
    v_wh      purchase_order.warehouse_id%TYPE;
    v_status  purchase_order.po_status%TYPE;
    v_total   NUMBER;
BEGIN
    BEGIN
        SELECT purchase_order_id, warehouse_id, po_status
          INTO v_po_id, v_wh, v_status
          FROM purchase_order
         WHERE po_no = p_po_no
           FOR UPDATE;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(-20110, 'Заказ ' || p_po_no || ' не найден');
    END;
    IF v_status <> 'SENT' THEN
        RAISE_APPLICATION_ERROR(-20111, 'Принять можно только отправленный заказ');
    END IF;

    -- MERGE не сообщает, сколько строк вставлено, а сколько обновлено: считаем вставки заранее
    SELECT COUNT(DISTINCT l.part_id)
      INTO p_inserted
      FROM purchase_order_line l
     WHERE l.purchase_order_id = v_po_id
       AND NOT EXISTS (SELECT 1 FROM stock s WHERE s.warehouse_id = v_wh AND s.part_id = l.part_id);

    MERGE INTO stock t
    USING (SELECT part_id, SUM(quantity) AS qty
             FROM purchase_order_line
            WHERE purchase_order_id = v_po_id
            GROUP BY part_id) s
       ON (t.warehouse_id = v_wh AND t.part_id = s.part_id)
     WHEN MATCHED THEN
        UPDATE SET t.quantity = t.quantity + s.qty, t.updated_at = SYS_EXTRACT_UTC(SYSTIMESTAMP)
     WHEN NOT MATCHED THEN
        INSERT (warehouse_id, part_id, quantity, min_quantity) VALUES (v_wh, s.part_id, s.qty, 0);
    v_total := SQL%ROWCOUNT;
    p_updated := v_total - p_inserted;

    UPDATE purchase_order SET po_status = 'RECEIVED' WHERE purchase_order_id = v_po_id;
END receive_purchase_order;
/

-- Создание сотрудника: GUID по умолчанию возвращается через RETURNING INTO
CREATE OR REPLACE PROCEDURE create_employee(
    p_personnel_no IN  CHAR,
    p_last_name    IN  VARCHAR2,
    p_first_name   IN  VARCHAR2,
    p_middle_name  IN  VARCHAR2,
    p_birth_date   IN  DATE,
    p_hire_date    IN  DATE,
    p_position_id  IN  NUMBER,
    p_org_unit_id  IN  NUMBER,
    p_email        IN  VARCHAR2 DEFAULT NULL,
    p_employee_id  OUT VARCHAR2) IS
BEGIN
    INSERT INTO employee (personnel_no, last_name, first_name, middle_name, birth_date, hire_date,
                          position_id, org_unit_id, email)
    VALUES (p_personnel_no, p_last_name, p_first_name, p_middle_name, p_birth_date, p_hire_date,
            p_position_id, p_org_unit_id, p_email)
    RETURNING employee_id INTO p_employee_id;
END create_employee;
/

-- ---------------------------------------------------------------------
-- 9. Представления персонала и склада
-- ---------------------------------------------------------------------
-- Тернарная «поставка» восстанавливается соединением трёх проекций (5НФ)
CREATE OR REPLACE VIEW v_supply AS
SELECT sp.supplier_id, sp.part_id, sf.facility_id
  FROM supplier_part sp
  JOIN supplier_facility sf ON sf.supplier_id = sp.supplier_id
  JOIN part_facility pf     ON pf.part_id = sp.part_id AND pf.facility_id = sf.facility_id;

-- Карточка сотрудника: LISTAGG и OUTER APPLY (с Oracle 12c)
CREATE OR REPLACE VIEW v_employee_card AS
SELECT e.employee_id, e.personnel_no, e.full_name, p.position_name, e.org_unit_id,
       fn_employee_age(e.birth_date, TRUNC(SYSDATE)) AS age,
       ph.phones,
       lq.qualification_code AS last_qualification,
       lq.expires_on         AS last_qualification_expires
  FROM employee e
  JOIN position p ON p.position_id = e.position_id
  OUTER APPLY (SELECT LISTAGG(x.phone_no, ', ') WITHIN GROUP (ORDER BY x.phone_no) AS phones
                 FROM employee_phone x
                WHERE x.employee_id = e.employee_id) ph
  OUTER APPLY (SELECT q.qualification_code, q.expires_on
                 FROM employee_qualification q
                WHERE q.employee_id = e.employee_id
                ORDER BY q.issued_on DESC, q.qualification_code
                FETCH FIRST 1 ROW ONLY) lq;

-- Стоимость заказов (итог вычисляется, а не хранится)
CREATE OR REPLACE VIEW v_purchase_order_total AS
SELECT po.purchase_order_id, po.po_no, po.po_status,
       SUM(l.quantity * l.unit_price) AS total_amount,
       COUNT(*)                       AS line_count
  FROM purchase_order po
  JOIN purchase_order_line l ON l.purchase_order_id = po.purchase_order_id
 GROUP BY po.purchase_order_id, po.po_no, po.po_status;

-- Родитель категории: узел, путь которого — путь потомка без последнего элемента
CREATE OR REPLACE VIEW v_part_category_tree AS
SELECT c.category_id, c.category_node,
       REGEXP_COUNT(c.category_node, '/') - 1 AS depth,
       c.category_name,
       p.category_name AS parent_name
  FROM part_category c
  LEFT JOIN part_category p
         ON p.category_node = SUBSTR(c.category_node, 1, INSTR(c.category_node, '/', -1, 2))
        AND p.category_id <> c.category_id;

EXIT
