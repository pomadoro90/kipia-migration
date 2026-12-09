-- =====================================================================
--  Источник: MySQL — хранимый код базы kipia
--  Тот же набор правил и операций, что в Oracle (PL/SQL) и MS SQL (T-SQL),
--  в средствах MySQL:
--    строчные триггеры (по одному на событие), SIGNAL SQLSTATE,
--    процедуры вместо пакета (переменная пакета -> переменная сессии @...),
--    JSON-массив вместо коллекции (JSON_TABLE), INSERT ... ON DUPLICATE KEY
--    UPDATE вместо MERGE, WITH RECURSIVE, LATERAL, GROUP_CONCAT, представления
--    вместо материализованного представления и синонима.
--  Триггеры создаются ПОСЛЕ загрузки данных: LOAD DATA их бы запускал,
--  а отключить триггер в MySQL нельзя.
--  Запуск: mysql -uroot -p kipia < 02_code.sql
-- =====================================================================
USE kipia;
SET NAMES utf8mb4;
SET time_zone = '+00:00';
DELIMITER $$

-- ---------------------------------------------------------------------
-- 1. Согласованность подтипов: sensor — только для модели-СИ,
--    valve — только для модели-арматуры. MySQL: один триггер — одно событие.
-- ---------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_sensor_subtype_bi $$
CREATE TRIGGER trg_sensor_subtype_bi BEFORE INSERT ON sensor
FOR EACH ROW
BEGIN
    IF NOT EXISTS (SELECT 1 FROM equipment e JOIN sensor_model sm ON sm.model_id = e.model_id
                    WHERE e.equipment_id = NEW.equipment_id) THEN
        SIGNAL SQLSTATE '45010' SET MESSAGE_TEXT = 'Оборудование не является средством измерения';
    END IF;
END $$

DROP TRIGGER IF EXISTS trg_sensor_subtype_bu $$
CREATE TRIGGER trg_sensor_subtype_bu BEFORE UPDATE ON sensor
FOR EACH ROW
BEGIN
    IF NEW.equipment_id <> OLD.equipment_id
       AND NOT EXISTS (SELECT 1 FROM equipment e JOIN sensor_model sm ON sm.model_id = e.model_id
                        WHERE e.equipment_id = NEW.equipment_id) THEN
        SIGNAL SQLSTATE '45010' SET MESSAGE_TEXT = 'Оборудование не является средством измерения';
    END IF;
END $$

DROP TRIGGER IF EXISTS trg_valve_subtype_bi $$
CREATE TRIGGER trg_valve_subtype_bi BEFORE INSERT ON valve
FOR EACH ROW
BEGIN
    IF NOT EXISTS (SELECT 1 FROM equipment e JOIN valve_model vm ON vm.model_id = e.model_id
                    WHERE e.equipment_id = NEW.equipment_id) THEN
        SIGNAL SQLSTATE '45011' SET MESSAGE_TEXT = 'Оборудование не является арматурой';
    END IF;
END $$

DROP TRIGGER IF EXISTS trg_valve_subtype_bu $$
CREATE TRIGGER trg_valve_subtype_bu BEFORE UPDATE ON valve
FOR EACH ROW
BEGIN
    IF NEW.equipment_id <> OLD.equipment_id
       AND NOT EXISTS (SELECT 1 FROM equipment e JOIN valve_model vm ON vm.model_id = e.model_id
                        WHERE e.equipment_id = NEW.equipment_id) THEN
        SIGNAL SQLSTATE '45011' SET MESSAGE_TEXT = 'Оборудование не является арматурой';
    END IF;
END $$

-- ---------------------------------------------------------------------
-- 2. Тревоги по уставкам (тот же алгоритм, что в Oracle и генераторе)
-- ---------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_measurement_alarm $$
CREATE TRIGGER trg_measurement_alarm AFTER INSERT ON measurement
FOR EACH ROW
BEGIN
    DECLARE v_low, v_high DOUBLE;
    DECLARE v_kind, v_open_kind CHAR(2) DEFAULT NULL;
    DECLARE v_open_at DATETIME DEFAULT NULL;

    SELECT setpoint_low, setpoint_high INTO v_low, v_high
      FROM sensor WHERE equipment_id = NEW.sensor_id;

    SET v_kind = CASE
                   WHEN v_low  IS NOT NULL AND NEW.meas_value < v_low  THEN 'LO'
                   WHEN v_high IS NOT NULL AND NEW.meas_value > v_high THEN 'HI'
                 END;

    -- MySQL: SELECT INTO без строк не ошибка — переменные остаются NULL
    SELECT alarm_kind, raised_at INTO v_open_kind, v_open_at
      FROM alarm_event WHERE sensor_id = NEW.sensor_id AND cleared_at IS NULL
     LIMIT 1;

    IF v_open_kind IS NOT NULL AND (v_kind IS NULL OR v_kind <> v_open_kind) THEN
        UPDATE alarm_event SET cleared_at = NEW.measured_at
         WHERE sensor_id = NEW.sensor_id AND raised_at = v_open_at;
    END IF;

    IF v_kind IS NOT NULL AND (v_open_kind IS NULL OR v_kind <> v_open_kind) THEN
        INSERT INTO alarm_event (sensor_id, raised_at, alarm_kind)
        VALUES (NEW.sensor_id, NEW.measured_at, v_kind);
    END IF;
END $$

-- ---------------------------------------------------------------------
-- 3. Аудит остатков: строчные триггеры OLD/NEW (по одному на событие)
-- ---------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_stock_audit_ai $$
CREATE TRIGGER trg_stock_audit_ai AFTER INSERT ON stock
FOR EACH ROW
    INSERT INTO stock_audit (warehouse_id, part_id, old_qty, new_qty, changed_by)
    VALUES (NEW.warehouse_id, NEW.part_id, NULL, NEW.quantity, CURRENT_USER()) $$

DROP TRIGGER IF EXISTS trg_stock_audit_au $$
CREATE TRIGGER trg_stock_audit_au AFTER UPDATE ON stock
FOR EACH ROW
BEGIN
    IF NOT (NEW.quantity <=> OLD.quantity) THEN        -- <=> — сравнение, безопасное к NULL
        INSERT INTO stock_audit (warehouse_id, part_id, old_qty, new_qty, changed_by)
        VALUES (NEW.warehouse_id, NEW.part_id, OLD.quantity, NEW.quantity, CURRENT_USER());
    END IF;
END $$

DROP TRIGGER IF EXISTS trg_stock_audit_ad $$
CREATE TRIGGER trg_stock_audit_ad AFTER DELETE ON stock
FOR EACH ROW
    INSERT INTO stock_audit (warehouse_id, part_id, old_qty, new_qty, changed_by)
    VALUES (OLD.warehouse_id, OLD.part_id, OLD.quantity, NULL, CURRENT_USER()) $$

-- ---------------------------------------------------------------------
-- 4. Отсутствия одного сотрудника не пересекаются
-- ---------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_absence_no_overlap_bi $$
CREATE TRIGGER trg_absence_no_overlap_bi BEFORE INSERT ON employee_absence
FOR EACH ROW
BEGIN
    IF EXISTS (SELECT 1 FROM employee_absence a
                WHERE a.employee_id = NEW.employee_id
                  AND a.starts_at < NEW.ends_at AND NEW.starts_at < a.ends_at) THEN
        SIGNAL SQLSTATE '45101' SET MESSAGE_TEXT = 'Периоды отсутствия сотрудника пересекаются';
    END IF;
END $$

DROP TRIGGER IF EXISTS trg_absence_no_overlap_bu $$
CREATE TRIGGER trg_absence_no_overlap_bu BEFORE UPDATE ON employee_absence
FOR EACH ROW
BEGIN
    IF EXISTS (SELECT 1 FROM employee_absence a
                WHERE a.employee_id = NEW.employee_id AND a.absence_id <> OLD.absence_id
                  AND a.starts_at < NEW.ends_at AND NEW.starts_at < a.ends_at) THEN
        SIGNAL SQLSTATE '45101' SET MESSAGE_TEXT = 'Периоды отсутствия сотрудника пересекаются';
    END IF;
END $$

-- ---------------------------------------------------------------------
-- 5. Обслуживание (аналог пакета PKG_MAINTENANCE): пакетов в MySQL нет —
--    процедуры и функции с общим префиксом maint_
-- ---------------------------------------------------------------------
-- MySQL: автономных транзакций нет — запись журнала откатится вместе
-- с транзакцией вызывающего (в Oracle и PostgreSQL она сохраняется)
DROP PROCEDURE IF EXISTS maint_log_error $$
CREATE PROCEDURE maint_log_error(IN p_source VARCHAR(128), IN p_message TEXT)
BEGIN
    INSERT INTO error_log (source_name, message) VALUES (LEFT(p_source, 128), LEFT(p_message, 4000));
END $$

-- Работы передаются JSON-массивом строк: '["Осмотр", "Смазка"]'
DROP PROCEDURE IF EXISTS maint_create_order $$
CREATE PROCEDURE maint_create_order(
    IN  p_equipment_id   INT,
    IN  p_maint_type     VARCHAR(4),
    IN  p_planned_start  DATETIME,
    IN  p_duration_hours INT,
    IN  p_tasks          JSON,
    OUT p_order_id       INT)
BEGIN
    DECLARE v_msg TEXT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT;
        CALL maint_log_error('maint_create_order', v_msg);
        RESIGNAL;
    END;

    INSERT INTO maint_order (order_no, equipment_id, maint_type_code, planned_start, planned_duration)
    VALUES (CONCAT('TMP-', LEFT(REPLACE(UUID(), '-', ''), 16)), p_equipment_id, p_maint_type, p_planned_start,
            SEC_TO_TIME(p_duration_hours * 3600));
    SET p_order_id = LAST_INSERT_ID();

    UPDATE maint_order
       SET order_no = CONCAT(p_maint_type, '-', YEAR(p_planned_start), '-', LPAD(p_order_id, 6, '0'))
     WHERE order_id = p_order_id;

    IF p_tasks IS NOT NULL THEN
        INSERT INTO maint_task (order_id, line_no, task_text)
        SELECT p_order_id, t.ord, t.txt
          FROM JSON_TABLE(p_tasks, '$[*]' COLUMNS (ord FOR ORDINALITY, txt VARCHAR(400) PATH '$')) t;
    END IF;

    SET @pkg_maintenance_last_order_id = p_order_id;   -- «переменная пакета»
END $$

DROP FUNCTION IF EXISTS maint_last_order_id $$
CREATE FUNCTION maint_last_order_id() RETURNS INT
NO SQL
BEGIN
    RETURN @pkg_maintenance_last_order_id;
END $$

DROP PROCEDURE IF EXISTS maint_start_order $$
CREATE PROCEDURE maint_start_order(IN p_order_id INT, IN p_at TIMESTAMP)
BEGIN
    UPDATE maint_order
       SET order_status = 'IN_WORK', actual_start = COALESCE(p_at, UTC_TIMESTAMP())
     WHERE order_id = p_order_id AND order_status = 'PLANNED';
    IF ROW_COUNT() = 0 THEN
        SIGNAL SQLSTATE '45001' SET MESSAGE_TEXT = 'Наряд не найден или уже начат';
    END IF;
END $$

DROP PROCEDURE IF EXISTS maint_complete_task $$
CREATE PROCEDURE maint_complete_task(IN p_order_id INT, IN p_line_no INT)
BEGIN
    UPDATE maint_task SET done_flag = 1 WHERE order_id = p_order_id AND line_no = p_line_no;
    IF ROW_COUNT() = 0 THEN
        SIGNAL SQLSTATE '02000' SET MESSAGE_TEXT = 'Работа не найдена';
    END IF;
END $$

DROP PROCEDURE IF EXISTS maint_close_order $$
CREATE PROCEDURE maint_close_order(IN p_order_id INT, IN p_at TIMESTAMP)
BEGIN
    DECLARE v_open INT;
    DECLARE v_msg TEXT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        GET DIAGNOSTICS CONDITION 1 v_msg = MESSAGE_TEXT;
        CALL maint_log_error('maint_close_order', v_msg);
        RESIGNAL;
    END;

    SELECT COUNT(*) INTO v_open FROM maint_task WHERE order_id = p_order_id AND done_flag = 0;
    IF v_open > 0 THEN
        SET v_msg = CONCAT('В наряде ', p_order_id, ' не выполнено работ: ', v_open);
        SIGNAL SQLSTATE '45002' SET MESSAGE_TEXT = v_msg;
    END IF;

    UPDATE maint_order
       SET order_status = 'DONE', actual_end = COALESCE(p_at, UTC_TIMESTAMP())
     WHERE order_id = p_order_id AND order_status = 'IN_WORK';
    IF ROW_COUNT() = 0 THEN
        SIGNAL SQLSTATE '45003' SET MESSAGE_TEXT = 'Наряд не в работе';
    END IF;
END $$

-- MERGE в MySQL нет: вставка или исправление статуса с тем же моментом начала
DROP PROCEDURE IF EXISTS maint_set_status $$
CREATE PROCEDURE maint_set_status(IN p_equipment_id INT, IN p_status VARCHAR(16), IN p_from DATETIME)
BEGIN
    INSERT INTO equip_status_hist (equipment_id, valid_from, status_code)
    VALUES (p_equipment_id, COALESCE(p_from, NOW()), p_status)
    ON DUPLICATE KEY UPDATE status_code = VALUES(status_code);
END $$

-- Производная величина не хранится, а вычисляется
DROP FUNCTION IF EXISTS maint_next_calibration_date $$
CREATE FUNCTION maint_next_calibration_date(p_sensor_id INT) RETURNS DATE
READS SQL DATA
BEGIN
    DECLARE v_due DATE;
    SELECT DATE_ADD(COALESCE((SELECT MAX(c.calibrated_on) FROM calibration c
                               WHERE c.sensor_id = s.equipment_id AND c.result = 'P'), e.installed_on),
                    INTERVAL sm.calib_interval_months MONTH)
      INTO v_due
      FROM sensor s
      JOIN equipment e     ON e.equipment_id = s.equipment_id
      JOIN sensor_model sm ON sm.model_id = e.model_id
     WHERE s.equipment_id = p_sensor_id;
    RETURN v_due;
END $$

DROP FUNCTION IF EXISTS maint_sensor_health $$
CREATE FUNCTION maint_sensor_health(p_sensor_id INT, p_from DATETIME, p_to DATETIME) RETURNS DECIMAL(5,2)
READS SQL DATA
BEGIN
    DECLARE v_share DECIMAL(5,2);
    SELECT ROUND(AVG(quality = 'G') * 100, 2) INTO v_share
      FROM measurement
     WHERE sensor_id = p_sensor_id AND measured_at >= p_from AND measured_at < p_to;
    RETURN v_share;
END $$

-- ---------------------------------------------------------------------
-- 6. Персонал и склад
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS fn_employee_age $$
CREATE FUNCTION fn_employee_age(p_birth_date DATE, p_on_date DATE) RETURNS INT
DETERMINISTIC NO SQL
BEGIN
    RETURN TIMESTAMPDIFF(YEAR, p_birth_date, p_on_date);   -- полных лет
END $$

-- Табличных функций в MySQL нет: процедура возвращает набор строк
DROP PROCEDURE IF EXISTS usp_employee_qualifications $$
CREATE PROCEDURE usp_employee_qualifications(IN p_employee_id CHAR(36), IN p_on_date DATE)
BEGIN
    SELECT q.qualification_code, q.qualification_name, eq.issued_on, eq.expires_on, eq.certificate_no,
           p_on_date BETWEEN eq.issued_on AND eq.expires_on AS is_valid
      FROM employee_qualification eq
      JOIN qualification q ON q.qualification_code = eq.qualification_code
     WHERE eq.employee_id = p_employee_id;
END $$

DROP PROCEDURE IF EXISTS usp_stock_report $$
CREATE PROCEDURE usp_stock_report(IN p_warehouse_code VARCHAR(10), IN p_top INT)
BEGIN
    SELECT w.warehouse_code, p.part_no, p.part_name, s.quantity, s.min_quantity,
           s.min_quantity - s.quantity AS shortage
      FROM stock s
      JOIN warehouse w ON w.warehouse_id = s.warehouse_id
      JOIN spare_part p ON p.part_id = s.part_id
     WHERE s.quantity < s.min_quantity
       AND (p_warehouse_code IS NULL OR w.warehouse_code = p_warehouse_code)
     ORDER BY shortage DESC, w.warehouse_code, p.part_no
     LIMIT p_top;
END $$

-- Приёмка заказа: транзакция, блокировка заказа, «MERGE» через ON DUPLICATE KEY UPDATE.
-- ROW_COUNT() после INSERT ... ON DUPLICATE KEY: 1 — вставка, 2 — обновление.
DROP PROCEDURE IF EXISTS usp_receive_purchase_order $$
CREATE PROCEDURE usp_receive_purchase_order(IN p_po_no VARCHAR(20), OUT p_inserted INT, OUT p_updated INT)
BEGIN
    DECLARE v_po_id INT;
    DECLARE v_wh SMALLINT;
    DECLARE v_status VARCHAR(10);
    DECLARE v_part, v_qty, v_done INT DEFAULT 0;
    DECLARE cur CURSOR FOR SELECT part_id, SUM(quantity) FROM purchase_order_line
                            WHERE purchase_order_id = v_po_id GROUP BY part_id;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = 1;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    SET p_inserted = 0, p_updated = 0;
    START TRANSACTION;
    SELECT purchase_order_id, warehouse_id, po_status INTO v_po_id, v_wh, v_status
      FROM purchase_order WHERE po_no = p_po_no FOR UPDATE;
    IF v_po_id IS NULL THEN
        SIGNAL SQLSTATE '45110' SET MESSAGE_TEXT = 'Заказ не найден';
    END IF;
    IF v_status <> 'SENT' THEN
        SIGNAL SQLSTATE '45111' SET MESSAGE_TEXT = 'Принять можно только отправленный заказ';
    END IF;

    OPEN cur;
    read_loop: LOOP
        FETCH cur INTO v_part, v_qty;
        IF v_done THEN LEAVE read_loop; END IF;
        INSERT INTO stock (warehouse_id, part_id, quantity, min_quantity)
        VALUES (v_wh, v_part, v_qty, 0)
        ON DUPLICATE KEY UPDATE quantity = quantity + VALUES(quantity), updated_at = UTC_TIMESTAMP(3);
        IF ROW_COUNT() = 1 THEN SET p_inserted = p_inserted + 1; ELSE SET p_updated = p_updated + 1; END IF;
    END LOOP;
    CLOSE cur;

    UPDATE purchase_order SET po_status = 'RECEIVED' WHERE purchase_order_id = v_po_id;
    COMMIT;
END $$

-- GUID генерируется заранее и возвращается OUT-параметром
DROP PROCEDURE IF EXISTS usp_create_employee $$
CREATE PROCEDURE usp_create_employee(
    IN p_personnel_no CHAR(8), IN p_last_name VARCHAR(60), IN p_first_name VARCHAR(60),
    IN p_middle_name VARCHAR(60), IN p_birth_date DATE, IN p_hire_date DATE,
    IN p_position_id SMALLINT, IN p_org_unit_id INT, IN p_email VARCHAR(120),
    OUT p_employee_id CHAR(36))
BEGIN
    SET p_employee_id = UUID();
    INSERT INTO employee (employee_id, personnel_no, last_name, first_name, middle_name, birth_date, hire_date,
                          position_id, org_unit_id, email)
    VALUES (p_employee_id, p_personnel_no, p_last_name, p_first_name, p_middle_name, p_birth_date, p_hire_date,
            p_position_id, p_org_unit_id, p_email);
END $$

DELIMITER ;

-- ---------------------------------------------------------------------
-- 7. Представления
-- ---------------------------------------------------------------------
-- Иерархия подразделений: рекурсивный CTE (с MySQL 8.0)
CREATE OR REPLACE VIEW v_org_tree AS
WITH RECURSIVE t AS (
    SELECT org_unit_id, parent_id, unit_code, unit_name,
           1 AS depth,
           CAST(CONCAT('/', unit_code) AS CHAR(1000)) AS path,
           unit_code AS root_code
      FROM org_unit
     WHERE parent_id IS NULL
    UNION ALL
    SELECT c.org_unit_id, c.parent_id, c.unit_code, c.unit_name,
           t.depth + 1, CONCAT(t.path, '/', c.unit_code), t.root_code
      FROM org_unit c
      JOIN t ON c.parent_id = t.org_unit_id
)
SELECT org_unit_id, parent_id, unit_code, unit_name, depth, path, root_code,
       NOT EXISTS (SELECT 1 FROM org_unit x WHERE x.parent_id = t.org_unit_id) AS is_leaf
  FROM t;

-- Текущий статус: последняя запись истории (оконная функция)
CREATE OR REPLACE VIEW v_equipment_current AS
SELECT e.equipment_id, e.serial_no, m.model_name, mf.manufacturer_name, t.type_name, f.facility_code,
       h.status_code AS current_status, h.valid_from AS status_since
  FROM equipment e
  JOIN equipment_model m ON m.model_id = e.model_id
  JOIN manufacturer mf   ON mf.manufacturer_id = m.manufacturer_id
  JOIN equipment_type t  ON t.equipment_type_id = m.equipment_type_id
  JOIN facility f        ON f.facility_id = e.facility_id
  LEFT JOIN (SELECT equipment_id, status_code, valid_from,
                    ROW_NUMBER() OVER (PARTITION BY equipment_id ORDER BY valid_from DESC) AS rn
               FROM equip_status_hist) h
         ON h.equipment_id = e.equipment_id AND h.rn = 1;

CREATE OR REPLACE VIEW v_calibration_due AS
SELECT s.equipment_id AS sensor_id, s.tag, sm.calib_interval_months, lc.last_calibrated_on,
       DATE_ADD(COALESCE(lc.last_calibrated_on, e.installed_on), INTERVAL sm.calib_interval_months MONTH) AS next_due_on,
       CASE SIGN(DATEDIFF(DATE_ADD(COALESCE(lc.last_calibrated_on, e.installed_on),
                                   INTERVAL sm.calib_interval_months MONTH), CURDATE()))
            WHEN -1 THEN 'OVERDUE' WHEN 0 THEN 'TODAY' ELSE 'OK' END AS due_state
  FROM sensor s
  JOIN equipment e     ON e.equipment_id = s.equipment_id
  JOIN sensor_model sm ON sm.model_id = e.model_id
  LEFT JOIN (SELECT sensor_id, MAX(calibrated_on) AS last_calibrated_on
               FROM calibration WHERE result = 'P' GROUP BY sensor_id) lc
         ON lc.sensor_id = s.equipment_id;

-- MySQL: материализованных представлений нет — обычное представление
CREATE OR REPLACE VIEW v_sensor_daily AS
SELECT sensor_id, DATE(measured_at) AS meas_day, COUNT(*) AS n,
       MIN(meas_value) AS v_min, MAX(meas_value) AS v_max, AVG(meas_value) AS v_avg,
       SUM(quality = 'G') AS n_good
  FROM measurement
 GROUP BY sensor_id, DATE(measured_at);

-- MySQL: синонимов нет — представление
CREATE OR REPLACE VIEW meas AS SELECT * FROM measurement;

-- Тернарная «поставка» восстанавливается соединением трёх проекций (5НФ)
CREATE OR REPLACE VIEW v_supply AS
SELECT sp.supplier_id, sp.part_id, sf.facility_id
  FROM supplier_part sp
  JOIN supplier_facility sf ON sf.supplier_id = sp.supplier_id
  JOIN part_facility pf     ON pf.part_id = sp.part_id AND pf.facility_id = sf.facility_id;

-- Карточка сотрудника: GROUP_CONCAT и LATERAL (с MySQL 8.0.14)
CREATE OR REPLACE VIEW v_employee_card AS
SELECT e.employee_id, e.personnel_no, e.full_name, p.position_name, e.org_unit_id,
       fn_employee_age(e.birth_date, CURDATE()) AS age,
       ph.phones,
       lq.qualification_code AS last_qualification,
       lq.expires_on         AS last_qualification_expires
  FROM employee e
  JOIN position p ON p.position_id = e.position_id
  LEFT JOIN LATERAL (SELECT GROUP_CONCAT(x.phone_no ORDER BY x.phone_no SEPARATOR ', ') AS phones
                       FROM employee_phone x WHERE x.employee_id = e.employee_id) ph ON TRUE
  LEFT JOIN LATERAL (SELECT q.qualification_code, q.expires_on
                       FROM employee_qualification q WHERE q.employee_id = e.employee_id
                      ORDER BY q.issued_on DESC, q.qualification_code LIMIT 1) lq ON TRUE;

CREATE OR REPLACE VIEW v_purchase_order_total AS
SELECT po.purchase_order_id, po.po_no, po.po_status,
       SUM(l.quantity * l.unit_price) AS total_amount, COUNT(*) AS line_count
  FROM purchase_order po
  JOIN purchase_order_line l ON l.purchase_order_id = po.purchase_order_id
 GROUP BY po.purchase_order_id, po.po_no, po.po_status;

-- Родитель категории — узел с путём без последнего элемента
CREATE OR REPLACE VIEW v_part_category_tree AS
SELECT c.category_id, c.category_node,
       LENGTH(c.category_node) - LENGTH(REPLACE(c.category_node, '/', '')) - 1 AS depth,
       c.category_name, p.category_name AS parent_name
  FROM part_category c
  LEFT JOIN part_category p
         ON p.category_node = CONCAT(SUBSTRING_INDEX(TRIM(TRAILING '/' FROM c.category_node), '/',
                                     LENGTH(c.category_node) - LENGTH(REPLACE(c.category_node, '/', '')) - 1), '/')
        AND c.category_node <> p.category_node;
