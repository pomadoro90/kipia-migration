-- =====================================================================
--  Цель: хранимый код схемы kipia (одинаковый в трёх целевых базах).
--  Соответствие объектов источников и PostgreSQL:
--
--  Oracle (PL/SQL)          MySQL                     MS SQL (T-SQL)              PostgreSQL
--  ------------------------ ------------------------- --------------------------- --------------------------------
--  seq + trg_*_bi           AUTO_INCREMENT            IDENTITY                    identity-столбец (триггер не нужен)
--  trg_sensor_subtype       trg_sensor_subtype_bi/bu  trg_Sensor_Subtype          kipia.trg_sensor_subtype
--  trg_measurement_alarm    trg_measurement_alarm     trg_Measurement_Alarm       kipia.trg_measurement_alarm
--  trg_stock_audit          trg_stock_audit_ai/au/ad  trg_Stock_Audit             3 триггера уровня оператора
--  trg_absence_no_overlap   trg_absence_no_overlap_*  trg_EmployeeAbsence_NoOverlap  EXCLUDE USING gist (кода нет)
--  PACKAGE pkg_maintenance  процедуры maint_*         схема maint (процедуры)     схема pkg_maintenance
--    g_last_order_id        @pkg_maintenance_...      SESSION_CONTEXT             параметр сессии (set_config)
--    AUTONOMOUS_TRANSACTION нет (запись откатится)    табличная переменная        dblink (отдельное соединение)
--    SYS.ODCIVARCHAR2LIST   JSON-массив               табличный параметр / JSON   text[]
--  employee_age             fn_employee_age           dbo.fn_EmployeeAge          kipia.employee_age
--  stock_report (REFCURSOR) usp_stock_report          dbo.usp_StockReport         функция RETURNS TABLE
--  receive_purchase_order   ... ON DUPLICATE KEY      MERGE ... OUTPUT $action    MERGE ... RETURNING merge_action()
--  v_org_tree (CONNECT BY)  WITH RECURSIVE            WITH (рекурсивный CTE)      WITH RECURSIVE
--  mv_sensor_daily (MV)     v_sensor_daily (VIEW)     v_SensorDaily (VIEW)        MATERIALIZED VIEW
--  SYNONYM meas             VIEW meas                 SYNONYM dbo.Meas            представление
-- =====================================================================
\set ON_ERROR_STOP on
SET search_path = kipia, public;

-- ---------------------------------------------------------------------
-- 1. Согласованность подтипов
--    МИГР: в PostgreSQL тело триггера — отдельная функция RETURNS trigger;
--          RAISE_APPLICATION_ERROR(-20010, ...) -> RAISE EXCEPTION с SQLSTATE.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION kipia.trg_sensor_subtype()
RETURNS trigger LANGUAGE plpgsql AS
$$
BEGIN
    IF NOT EXISTS (SELECT 1
                     FROM kipia.equipment e
                     JOIN kipia.sensor_model sm ON sm.model_id = e.model_id
                    WHERE e.equipment_id = NEW.equipment_id) THEN
        RAISE EXCEPTION 'Оборудование % не является средством измерения', NEW.equipment_id
              USING ERRCODE = 'P0010';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_sensor_subtype
BEFORE INSERT OR UPDATE OF equipment_id ON kipia.sensor
FOR EACH ROW EXECUTE FUNCTION kipia.trg_sensor_subtype();

CREATE OR REPLACE FUNCTION kipia.trg_valve_subtype()
RETURNS trigger LANGUAGE plpgsql AS
$$
BEGIN
    IF NOT EXISTS (SELECT 1
                     FROM kipia.equipment e
                     JOIN kipia.valve_model vm ON vm.model_id = e.model_id
                    WHERE e.equipment_id = NEW.equipment_id) THEN
        RAISE EXCEPTION 'Оборудование % не является арматурой', NEW.equipment_id
              USING ERRCODE = 'P0011';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_valve_subtype
BEFORE INSERT OR UPDATE OF equipment_id ON kipia.valve
FOR EACH ROW EXECUTE FUNCTION kipia.trg_valve_subtype();

-- ---------------------------------------------------------------------
-- 2. Тревоги по уставкам (тот же алгоритм, что в Oracle)
--    МИГР: SELECT INTO без STRICT не бросает NO_DATA_FOUND — вместо
--          блока EXCEPTION используется проверка FOUND.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION kipia.trg_measurement_alarm()
RETURNS trigger LANGUAGE plpgsql AS
$$
DECLARE
    v_low       double precision;
    v_high      double precision;
    v_kind      char(2);
    v_open_kind char(2);
    v_open_at   timestamptz;
BEGIN
    SELECT setpoint_low, setpoint_high INTO STRICT v_low, v_high
      FROM kipia.sensor
     WHERE equipment_id = NEW.sensor_id;

    v_kind := CASE
                WHEN v_low  IS NOT NULL AND NEW.meas_value < v_low  THEN 'LO'
                WHEN v_high IS NOT NULL AND NEW.meas_value > v_high THEN 'HI'
              END;

    SELECT alarm_kind, raised_at INTO v_open_kind, v_open_at
      FROM kipia.alarm_event
     WHERE sensor_id = NEW.sensor_id AND cleared_at IS NULL;

    IF FOUND AND (v_kind IS NULL OR v_kind <> v_open_kind) THEN
        UPDATE kipia.alarm_event
           SET cleared_at = NEW.measured_at
         WHERE sensor_id = NEW.sensor_id AND raised_at = v_open_at;
    END IF;

    IF v_kind IS NOT NULL AND (v_open_kind IS NULL OR v_kind <> v_open_kind) THEN
        INSERT INTO kipia.alarm_event (sensor_id, raised_at, alarm_kind)
        VALUES (NEW.sensor_id, NEW.measured_at, v_kind);
    END IF;
    RETURN NULL;   -- AFTER-триггер: возвращаемое значение игнорируется
END;
$$;

-- Строчный триггер на секционированной таблице распространяется на все секции
CREATE TRIGGER trg_measurement_alarm
AFTER INSERT ON kipia.measurement
FOR EACH ROW EXECUTE FUNCTION kipia.trg_measurement_alarm();

-- ---------------------------------------------------------------------
-- 3. Бывший пакет PKG_MAINTENANCE
-- ---------------------------------------------------------------------
-- Автономная запись в журнал: отдельное соединение через dblink, поэтому
-- запись сохраняется даже при откате вызывающей транзакции.
CREATE OR REPLACE PROCEDURE pkg_maintenance.log_error(p_source text, p_message text)
LANGUAGE plpgsql AS
$$
BEGIN
    PERFORM dblink_exec(
        format('host=%s port=%s dbname=%s user=%s',
               split_part(current_setting('unix_socket_directories'), ',', 1),
               current_setting('port'), current_database(), current_user),
        format('INSERT INTO kipia.error_log (source_name, message) VALUES (%L, %L)',
               left(p_source, 128), p_message));
EXCEPTION WHEN OTHERS THEN
    -- журнал не должен ломать основную операцию
    RAISE WARNING 'log_error не записан: %', SQLERRM;
END;
$$;

CREATE OR REPLACE FUNCTION pkg_maintenance.create_order(
    p_equipment_id   integer,
    p_maint_type     varchar,
    p_planned_start  timestamp,
    p_duration_hours numeric,
    p_tasks          text[] DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql AS
$$
DECLARE
    v_id integer;
BEGIN
    -- МИГР: временный номер + UPDATE больше не нужны: номер строится из
    --       значения последовательности, полученного заранее.
    v_id := nextval(pg_get_serial_sequence('kipia.maint_order', 'order_id'));

    INSERT INTO kipia.maint_order (order_id, order_no, equipment_id, maint_type_code, planned_start, planned_duration)
    VALUES (v_id,
            p_maint_type || '-' || to_char(p_planned_start, 'YYYY') || '-' || lpad(v_id::text, 6, '0'),
            p_equipment_id, p_maint_type, p_planned_start,
            make_interval(hours => p_duration_hours::int));   -- МИГР: NUMTODSINTERVAL -> make_interval

    IF p_tasks IS NOT NULL THEN
        INSERT INTO kipia.maint_task (order_id, line_no, task_text)
        SELECT v_id, t.ord, t.txt
          FROM unnest(p_tasks) WITH ORDINALITY AS t(txt, ord);   -- МИГР: цикл FOR i IN 1..COUNT -> один INSERT
    END IF;

    -- МИГР: переменная состояния пакета -> пользовательский параметр сессии
    PERFORM set_config('pkg_maintenance.last_order_id', v_id::text, false);
    RETURN v_id;
EXCEPTION
    WHEN OTHERS THEN
        CALL pkg_maintenance.log_error('pkg_maintenance.create_order', SQLERRM);
        RAISE;
END;
$$;

CREATE OR REPLACE FUNCTION pkg_maintenance.last_order_id()
RETURNS integer
LANGUAGE sql STABLE AS
$$ SELECT nullif(current_setting('pkg_maintenance.last_order_id', true), '')::integer $$;

CREATE OR REPLACE PROCEDURE pkg_maintenance.start_order(p_order_id integer, p_at timestamptz DEFAULT clock_timestamp())
LANGUAGE plpgsql AS
$$
BEGIN
    UPDATE kipia.maint_order
       SET order_status = 'IN_WORK', actual_start = p_at
     WHERE order_id = p_order_id AND order_status = 'PLANNED';
    IF NOT FOUND THEN                                          -- МИГР: SQL%ROWCOUNT = 0 -> NOT FOUND
        RAISE EXCEPTION 'Наряд % не найден или уже начат', p_order_id USING ERRCODE = 'P0001';
    END IF;
END;
$$;

CREATE OR REPLACE PROCEDURE pkg_maintenance.complete_task(p_order_id integer, p_line_no integer)
LANGUAGE plpgsql AS
$$
BEGIN
    UPDATE kipia.maint_task SET done_flag = true
     WHERE order_id = p_order_id AND line_no = p_line_no;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Работа %/% не найдена', p_order_id, p_line_no USING ERRCODE = 'no_data_found';
    END IF;
END;
$$;

CREATE OR REPLACE PROCEDURE pkg_maintenance.close_order(p_order_id integer, p_at timestamptz DEFAULT clock_timestamp())
LANGUAGE plpgsql AS
$$
DECLARE
    v_open integer;
BEGIN
    SELECT count(*) INTO v_open
      FROM kipia.maint_task
     WHERE order_id = p_order_id AND NOT done_flag;
    IF v_open > 0 THEN
        RAISE EXCEPTION 'В наряде % не выполнено работ: %', p_order_id, v_open USING ERRCODE = 'P0002';
    END IF;

    UPDATE kipia.maint_order
       SET order_status = 'DONE', actual_end = p_at
     WHERE order_id = p_order_id AND order_status = 'IN_WORK';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Наряд % не в работе', p_order_id USING ERRCODE = 'P0003';
    END IF;
EXCEPTION
    WHEN OTHERS THEN
        CALL pkg_maintenance.log_error('pkg_maintenance.close_order', SQLERRM);
        RAISE;
END;
$$;

-- МИГР: MERGE ... USING (SELECT ... FROM dual) -> INSERT ... ON CONFLICT
CREATE OR REPLACE PROCEDURE pkg_maintenance.set_status(
    p_equipment_id integer, p_status varchar, p_from timestamp DEFAULT localtimestamp(0))
LANGUAGE sql AS
$$
    INSERT INTO kipia.equip_status_hist (equipment_id, valid_from, status_code)
    VALUES (p_equipment_id, p_from, p_status)
    ON CONFLICT (equipment_id, valid_from) DO UPDATE SET status_code = EXCLUDED.status_code;
$$;

CREATE OR REPLACE FUNCTION pkg_maintenance.next_calibration_date(p_sensor_id integer)
RETURNS date
LANGUAGE sql STABLE AS
$$
    -- МИГР: ADD_MONTHS -> + make_interval(months => n); NVL -> coalesce;
    --       NO_DATA_FOUND -> пустой результат SQL-функции = NULL
    SELECT (coalesce(lc.last_on, e.installed_on) + make_interval(months => sm.calib_interval_months))::date
      FROM kipia.sensor s
      JOIN kipia.equipment e     ON e.equipment_id = s.equipment_id
      JOIN kipia.sensor_model sm ON sm.model_id = e.model_id
      LEFT JOIN LATERAL (SELECT max(c.calibrated_on) AS last_on
                           FROM kipia.calibration c
                          WHERE c.sensor_id = s.equipment_id AND c.result = 'P') lc ON true
     WHERE s.equipment_id = p_sensor_id;
$$;

CREATE OR REPLACE FUNCTION pkg_maintenance.sensor_health(p_sensor_id integer, p_from timestamptz, p_to timestamptz)
RETURNS numeric
LANGUAGE sql STABLE AS
$$
    -- МИГР: AVG(DECODE(quality,'G',1,0)) -> доля через FILTER
    SELECT round(100.0 * count(*) FILTER (WHERE quality = 'G') / nullif(count(*), 0), 2)
      FROM kipia.measurement
     WHERE sensor_id = p_sensor_id AND measured_at >= p_from AND measured_at < p_to;
$$;

-- ---------------------------------------------------------------------
-- 4. Представления
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW kipia.v_org_tree AS
WITH RECURSIVE t AS (
    SELECT org_unit_id, parent_id, unit_code, unit_name,
           1                         AS depth,
           '/' || unit_code::text    AS path,
           unit_code                 AS root_code,
           ARRAY[unit_code::text]    AS sort_key
      FROM kipia.org_unit
     WHERE parent_id IS NULL
    UNION ALL
    SELECT c.org_unit_id, c.parent_id, c.unit_code, c.unit_name,
           t.depth + 1,
           t.path || '/' || c.unit_code,
           t.root_code,
           t.sort_key || c.unit_code::text
      FROM kipia.org_unit c
      JOIN t ON c.parent_id = t.org_unit_id
)
SELECT org_unit_id, parent_id, unit_code, unit_name, depth, path, root_code,
       -- МИГР: CONNECT_BY_ISLEAF -> NOT EXISTS
       (NOT EXISTS (SELECT 1 FROM kipia.org_unit x WHERE x.parent_id = t.org_unit_id))::int AS is_leaf
  FROM t
 ORDER BY sort_key;   -- МИГР: ORDER SIBLINGS BY -> сортировка по пути

CREATE OR REPLACE VIEW kipia.v_equipment_current AS
SELECT e.equipment_id, e.serial_no, m.model_name, mf.manufacturer_name, t.type_name, f.facility_code,
       h.status_code AS current_status,
       h.valid_from  AS status_since
  FROM kipia.equipment e
  JOIN kipia.equipment_model m ON m.model_id = e.model_id
  JOIN kipia.manufacturer mf   ON mf.manufacturer_id = m.manufacturer_id
  JOIN kipia.equipment_type t  ON t.equipment_type_id = m.equipment_type_id
  JOIN kipia.facility f        ON f.facility_id = e.facility_id
  LEFT JOIN (SELECT DISTINCT ON (equipment_id) equipment_id, status_code, valid_from   -- МИГР: KEEP DENSE_RANK LAST
               FROM kipia.equip_status_hist
              ORDER BY equipment_id, valid_from DESC) h
         ON h.equipment_id = e.equipment_id;

CREATE OR REPLACE VIEW kipia.v_calibration_due AS
SELECT s.equipment_id AS sensor_id,
       s.tag,
       sm.calib_interval_months,
       lc.last_calibrated_on,
       nd.next_due_on,
       CASE sign(nd.next_due_on - current_date)          -- МИГР: DECODE(SIGN(...)) -> CASE; TRUNC(SYSDATE) -> current_date
            WHEN -1 THEN 'OVERDUE' WHEN 0 THEN 'TODAY' ELSE 'OK' END AS due_state
  FROM kipia.sensor s
  JOIN kipia.equipment e     ON e.equipment_id = s.equipment_id
  JOIN kipia.sensor_model sm ON sm.model_id = e.model_id
  LEFT JOIN (SELECT sensor_id, max(calibrated_on) AS last_calibrated_on
               FROM kipia.calibration
              WHERE result = 'P'
              GROUP BY sensor_id) lc ON lc.sensor_id = s.equipment_id
  CROSS JOIN LATERAL (SELECT (coalesce(lc.last_calibrated_on, e.installed_on)
                              + make_interval(months => sm.calib_interval_months))::date AS next_due_on) nd;

-- МИГР: BUILD DEFERRED -> WITH NO DATA; уникальный индекс позволяет REFRESH ... CONCURRENTLY.
--       TRUNC(timestamp) -> date_trunc; сутки считаются в UTC, как в источнике.
CREATE MATERIALIZED VIEW kipia.mv_sensor_daily AS
SELECT sensor_id,
       (measured_at AT TIME ZONE 'UTC')::date AS meas_day,
       count(*)                               AS n,
       min(meas_value)                        AS v_min,
       max(meas_value)                        AS v_max,
       avg(meas_value)                        AS v_avg,
       count(*) FILTER (WHERE quality = 'G')  AS n_good
  FROM kipia.measurement
 GROUP BY sensor_id, (measured_at AT TIME ZONE 'UTC')::date
WITH NO DATA;
CREATE UNIQUE INDEX ux_mv_sensor_daily ON kipia.mv_sensor_daily (sensor_id, meas_day);

-- МИГР: SYNONYM -> представление (обновляемое: простой SELECT из одной таблицы)
CREATE OR REPLACE VIEW kipia.meas AS SELECT * FROM kipia.measurement;

-- =====================================================================
-- Часть II. Персонал и склад
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Аудит остатков
--    МИГР: псевдотаблицы inserted/deleted -> переходные таблицы
--          (REFERENCING NEW TABLE / OLD TABLE). Триггер с переходными
--          таблицами допускает только одно событие, поэтому их три,
--          а функция общая.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION kipia.trg_stock_audit()
RETURNS trigger LANGUAGE plpgsql AS
$$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO kipia.stock_audit (warehouse_id, part_id, old_qty, new_qty)
        SELECT i.warehouse_id, i.part_id, NULL, i.quantity FROM inserted i;
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO kipia.stock_audit (warehouse_id, part_id, old_qty, new_qty)
        SELECT d.warehouse_id, d.part_id, d.quantity, NULL FROM deleted d;
    ELSE
        INSERT INTO kipia.stock_audit (warehouse_id, part_id, old_qty, new_qty)
        SELECT coalesce(i.warehouse_id, d.warehouse_id), coalesce(i.part_id, d.part_id), d.quantity, i.quantity
          FROM inserted i
          FULL JOIN deleted d ON d.warehouse_id = i.warehouse_id AND d.part_id = i.part_id
         WHERE i.quantity IS DISTINCT FROM d.quantity;   -- МИГР: ISNULL(x,-1) <> ISNULL(y,-1) -> IS DISTINCT FROM
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_stock_audit_ins AFTER INSERT ON kipia.stock
REFERENCING NEW TABLE AS inserted
FOR EACH STATEMENT EXECUTE FUNCTION kipia.trg_stock_audit();

CREATE TRIGGER trg_stock_audit_upd AFTER UPDATE ON kipia.stock
REFERENCING OLD TABLE AS deleted NEW TABLE AS inserted
FOR EACH STATEMENT EXECUTE FUNCTION kipia.trg_stock_audit();

CREATE TRIGGER trg_stock_audit_del AFTER DELETE ON kipia.stock
REFERENCING OLD TABLE AS deleted
FOR EACH STATEMENT EXECUTE FUNCTION kipia.trg_stock_audit();

-- ---------------------------------------------------------------------
-- 2. Функции
-- ---------------------------------------------------------------------
-- МИГР: DATEDIFF(year, ...) с поправкой -> date_part('year', age(...))
CREATE OR REPLACE FUNCTION kipia.employee_age(p_birth_date date, p_on_date date)
RETURNS integer
LANGUAGE sql IMMUTABLE STRICT AS
$$ SELECT date_part('year', age(p_on_date, p_birth_date))::integer $$;

CREATE OR REPLACE FUNCTION kipia.employee_qualifications(p_employee_id uuid, p_on_date date)
RETURNS TABLE (qualification_code varchar, qualification_name varchar, issued_on date,
               expires_on date, certificate_no varchar, is_valid boolean)
LANGUAGE sql STABLE AS
$$
    SELECT q.qualification_code, q.qualification_name, eq.issued_on, eq.expires_on, eq.certificate_no,
           p_on_date BETWEEN eq.issued_on AND eq.expires_on
      FROM kipia.employee_qualification eq
      JOIN kipia.qualification q ON q.qualification_code = eq.qualification_code
     WHERE eq.employee_id = p_employee_id;
$$;

-- МИГР: процедура, возвращающая набор строк -> функция RETURNS TABLE;
--       TOP (@n) -> LIMIT; WITH (NOLOCK) удалён (MVCC не блокирует читателей).
CREATE OR REPLACE FUNCTION kipia.stock_report(p_warehouse_code varchar DEFAULT NULL, p_top integer DEFAULT 50)
RETURNS TABLE (warehouse_code varchar, part_no varchar, part_name varchar,
               quantity integer, min_quantity integer, shortage integer)
LANGUAGE sql STABLE AS
$$
    SELECT w.warehouse_code, p.part_no, p.part_name, s.quantity, s.min_quantity,
           s.min_quantity - s.quantity AS shortage
      FROM kipia.stock s
      JOIN kipia.warehouse w ON w.warehouse_id = s.warehouse_id
      JOIN kipia.spare_part p ON p.part_id = s.part_id
     WHERE s.quantity < s.min_quantity
       AND (p_warehouse_code IS NULL OR w.warehouse_code = p_warehouse_code)
     ORDER BY shortage DESC, w.warehouse_code, p.part_no
     LIMIT p_top;
$$;

-- ---------------------------------------------------------------------
-- 3. Приёмка заказа
--    МИГР: TRY/CATCH + ROLLBACK + THROW -> блок EXCEPTION (неявная точка
--          сохранения: всё, что сделано в блоке, откатывается автоматически);
--          OUTPUT $action INTO @t -> MERGE ... RETURNING merge_action() (PostgreSQL 17+);
--          WITH (UPDLOCK) -> SELECT ... FOR UPDATE;
--          THROW 51010 -> RAISE ... USING ERRCODE.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE kipia.receive_purchase_order(
    p_po_no    varchar,
    p_inserted INOUT integer DEFAULT NULL,
    p_updated  INOUT integer DEFAULT NULL)
LANGUAGE plpgsql AS
$$
DECLARE
    v_po_id        integer;
    v_warehouse_id smallint;
    v_status       varchar;
BEGIN
    SELECT purchase_order_id, warehouse_id, po_status
      INTO v_po_id, v_warehouse_id, v_status
      FROM kipia.purchase_order
     WHERE po_no = p_po_no
       FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Заказ % не найден', p_po_no USING ERRCODE = 'P5010';
    END IF;
    IF v_status <> 'SENT' THEN
        RAISE EXCEPTION 'Принять можно только отправленный заказ (статус %)', v_status USING ERRCODE = 'P5011';
    END IF;

    WITH m AS (
        MERGE INTO kipia.stock AS t
        USING (SELECT part_id, sum(quantity) AS qty
                 FROM kipia.purchase_order_line
                WHERE purchase_order_id = v_po_id
                GROUP BY part_id) AS s
           ON t.warehouse_id = v_warehouse_id AND t.part_id = s.part_id
        WHEN MATCHED THEN
            UPDATE SET quantity = t.quantity + s.qty,
                       updated_at = clock_timestamp() AT TIME ZONE 'UTC'
        WHEN NOT MATCHED THEN
            INSERT (warehouse_id, part_id, quantity, min_quantity)
            VALUES (v_warehouse_id, s.part_id, s.qty, 0)
        RETURNING merge_action() AS act
    )
    SELECT count(*) FILTER (WHERE act = 'INSERT'), count(*) FILTER (WHERE act = 'UPDATE')
      INTO p_inserted, p_updated
      FROM m;

    UPDATE kipia.purchase_order SET po_status = 'RECEIVED' WHERE purchase_order_id = v_po_id;
END;
$$;

-- МИГР: OUTPUT inserted.EmployeeId INTO @ids -> INSERT ... RETURNING
CREATE OR REPLACE FUNCTION kipia.create_employee(
    p_personnel_no char(8), p_last_name varchar, p_first_name varchar, p_middle_name varchar,
    p_birth_date date, p_hire_date date, p_position_id smallint, p_org_unit_id integer,
    p_email varchar DEFAULT NULL)
RETURNS uuid
LANGUAGE sql AS
$$
    INSERT INTO kipia.employee (personnel_no, last_name, first_name, middle_name, birth_date, hire_date,
                                   position_id, org_unit_id, email)
    VALUES (p_personnel_no, p_last_name, p_first_name, p_middle_name, p_birth_date, p_hire_date,
            p_position_id, p_org_unit_id, p_email)
    RETURNING employee_id;
$$;

-- ---------------------------------------------------------------------
-- 4. Представления
-- ---------------------------------------------------------------------
-- Тернарная «поставка» = соединение трёх проекций (5НФ)
CREATE OR REPLACE VIEW kipia.v_supply AS
SELECT sp.supplier_id, sp.part_id, sf.facility_id
  FROM kipia.supplier_part sp
  JOIN kipia.supplier_facility sf ON sf.supplier_id = sp.supplier_id
  JOIN kipia.part_facility pf     ON pf.part_id = sp.part_id AND pf.facility_id = sf.facility_id;

-- МИГР: OUTER APPLY -> LEFT JOIN LATERAL ... ON true; TOP (1) -> LIMIT 1;
--       STRING_AGG ... WITHIN GROUP (ORDER BY) -> string_agg(... ORDER BY ...)
CREATE OR REPLACE VIEW kipia.v_employee_card AS
SELECT e.employee_id, e.personnel_no, e.full_name, p.position_name, e.org_unit_id,
       kipia.employee_age(e.birth_date, current_date) AS age,
       ph.phones,
       lq.qualification_code AS last_qualification,
       lq.expires_on         AS last_qualification_expires
  FROM kipia.employee e
  JOIN kipia.position p ON p.position_id = e.position_id
  LEFT JOIN LATERAL (SELECT string_agg(x.phone_no, ', ' ORDER BY x.phone_no) AS phones
                       FROM kipia.employee_phone x
                      WHERE x.employee_id = e.employee_id) ph ON true
  LEFT JOIN LATERAL (SELECT q.qualification_code, q.expires_on
                       FROM kipia.employee_qualification q
                      WHERE q.employee_id = e.employee_id
                      ORDER BY q.issued_on DESC, q.qualification_code
                      LIMIT 1) lq ON true;

CREATE OR REPLACE VIEW kipia.v_purchase_order_total AS
SELECT po.purchase_order_id, po.po_no, po.po_status,
       sum(l.quantity * l.unit_price) AS total_amount,
       count(*)                       AS line_count
  FROM kipia.purchase_order po
  JOIN kipia.purchase_order_line l ON l.purchase_order_id = po.purchase_order_id
 GROUP BY po.purchase_order_id, po.po_no, po.po_status;

-- Иерархия категорий: все потомки узла /1/ (оператор <@ вместо IsDescendantOf)
CREATE OR REPLACE VIEW kipia.v_part_category_tree AS
SELECT c.category_id, c.category_node, nlevel(c.category_node) AS depth, c.category_name,
       p.category_name AS parent_name
  FROM kipia.part_category c
  LEFT JOIN kipia.part_category p ON p.category_node = subpath(c.category_node, 0, nlevel(c.category_node) - 1)
                                     AND nlevel(c.category_node) > 1;
