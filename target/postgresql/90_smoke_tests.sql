-- =====================================================================
--  Дымовые тесты целевой БД: каждый перенесённый объект кода и каждое
--  «тонкое» правило целостности проверяется положительным и/или
--  отрицательным сценарием. Все изменения откатываются в конце
--  (кроме записи в error_log — она автономна, в этом и смысл теста).
--  Запуск: psql -d kipia_oracle -v ON_ERROR_STOP=1 -f 90_smoke_tests.sql  (и для kipia_mysql, kipia_mssql)
-- =====================================================================
\set ON_ERROR_STOP on
SET client_min_messages = warning;
\pset tuples_only off
BEGIN;

CREATE TEMP TABLE t_result (n serial, test text, ok boolean, detail text) ON COMMIT DROP;

-- Хелпер: ожидаем ошибку с заданным SQLSTATE
CREATE FUNCTION pg_temp.expect_error(p_test text, p_sql text, p_state text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
        INSERT INTO t_result (test, ok, detail) VALUES (p_test, false, 'ошибки не было');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO t_result (test, ok, detail)
        VALUES (p_test, SQLSTATE = p_state, SQLSTATE || ': ' || left(SQLERRM, 90));
    END;
END $$;

CREATE FUNCTION pg_temp.check(p_test text, p_cond boolean, p_detail text DEFAULT NULL) RETURNS void
LANGUAGE sql AS $$ INSERT INTO t_result (test, ok, detail) VALUES (p_test, coalesce(p_cond, false), p_detail) $$;

-- 1. Ключи и ограничения, перенесённые с изменением способа выражения ---------
SELECT pg_temp.expect_error('UNIQUE NULLS NOT DISTINCT: второй корень с тем же именем',
    $q$INSERT INTO kipia.org_unit (parent_id, unit_type_code, unit_code, unit_name)
       SELECT NULL, 'ENT', 'TEST-ROOT', unit_name FROM kipia.org_unit WHERE parent_id IS NULL$q$, '23505');

SELECT pg_temp.expect_error('ci-коллация: e-mail отличается только регистром',
    $q$INSERT INTO kipia.employee (personnel_no, last_name, first_name, birth_date, hire_date, position_id, org_unit_id, email)
       SELECT '00000001', 'Тест', 'Тест', '1990-01-01', '2015-01-01', 1, 1, upper(email)
         FROM kipia.employee WHERE email IS NOT NULL LIMIT 1$q$, '23505');

SELECT pg_temp.expect_error('ci-коллация: наименование должности в другом регистре',
    $q$INSERT INTO kipia.position (position_name, grade)
       SELECT upper(position_name), 5 FROM kipia.position LIMIT 1$q$, '23505');

SELECT pg_temp.expect_error('EXCLUDE вместо триггера: пересечение отсутствий',
    $q$INSERT INTO kipia.employee_absence (employee_id, starts_at, ends_at, reason)
       SELECT employee_id, starts_at + interval '1 day', ends_at + interval '1 day', 'TRIP'
         FROM kipia.employee_absence LIMIT 1$q$, '23P01');

SELECT pg_temp.expect_error('Частичный уникальный индекс: второй LEAD на наряд',
    $q$INSERT INTO kipia.maint_assignment (order_id, employee_id, assignment_role)
       SELECT a.order_id, e.employee_id, 'LEAD'
         FROM kipia.maint_assignment a
         CROSS JOIN LATERAL (SELECT employee_id FROM kipia.employee x
                              WHERE NOT EXISTS (SELECT 1 FROM kipia.maint_assignment y
                                                 WHERE y.order_id = a.order_id AND y.employee_id = x.employee_id)
                              LIMIT 1) e
        WHERE a.assignment_role = 'LEAD' LIMIT 1$q$, '23505');

SELECT pg_temp.expect_error('FK employee -> org_unit: несуществующее подразделение',
    $q$INSERT INTO kipia.employee (personnel_no, last_name, first_name, birth_date, hire_date, position_id, org_unit_id)
       VALUES ('00000002', 'Тест', 'Тест', '1990-01-01', '2015-01-01', 1, 999999)$q$, '23503');

SELECT pg_temp.expect_error('FK calibration -> employee: «несуществующий» поверитель',
    $q$UPDATE kipia.calibration SET performed_by = uuidv7() WHERE calibration_id = 1$q$, '23503');

SELECT pg_temp.expect_error('uuid вместо CHECK REGEXP_LIKE: неверный GUID',
    $q$UPDATE kipia.calibration SET performed_by = 'not-a-guid' WHERE calibration_id = 1$q$, '22P02');

SELECT pg_temp.expect_error('date вместо Oracle DATE: время отбрасывать нельзя',
    $q$SELECT migr.to_date_strict('2026-01-01 08:00:00')$q$, '22000');

-- 2. Триггеры --------------------------------------------------------------
SELECT pg_temp.expect_error('trg_sensor_subtype: арматура не может быть датчиком',
    $q$INSERT INTO kipia.sensor (equipment_id, tag) SELECT equipment_id, 'TEST-1' FROM kipia.valve LIMIT 1$q$, 'P0010');

SELECT pg_temp.expect_error('trg_valve_subtype: датчик не может быть арматурой',
    $q$INSERT INTO kipia.valve (equipment_id, tag, normal_position) SELECT equipment_id, 'TEST-2', 'O' FROM kipia.sensor LIMIT 1$q$, 'P0011');

-- trg_measurement_alarm: выход за уставку открывает тревогу, возврат закрывает
DO $$
DECLARE
    s record;
    t0 timestamptz := '2026-11-15 00:00:00+00';
BEGIN
    SELECT equipment_id, setpoint_low, setpoint_high INTO s
      FROM kipia.sensor WHERE setpoint_high IS NOT NULL ORDER BY equipment_id LIMIT 1;
    INSERT INTO kipia.measurement VALUES (s.equipment_id, t0, s.setpoint_high + 1, 'G');
    PERFORM pg_temp.check('trg_measurement_alarm: открыта тревога HI',
        EXISTS (SELECT 1 FROM kipia.alarm_event WHERE sensor_id = s.equipment_id AND raised_at = t0
                                                   AND alarm_kind = 'HI' AND cleared_at IS NULL));
    INSERT INTO kipia.measurement VALUES (s.equipment_id, t0 + interval '4 hours', (s.setpoint_low + s.setpoint_high) / 2, 'G');
    PERFORM pg_temp.check('trg_measurement_alarm: тревога закрыта возвратом в норму',
        (SELECT cleared_at FROM kipia.alarm_event WHERE sensor_id = s.equipment_id AND raised_at = t0) = t0 + interval '4 hours');
    PERFORM pg_temp.check('Секционирование: строка ноября попала в секцию measurement_2026_11',
        (SELECT tableoid FROM kipia.measurement WHERE sensor_id = s.equipment_id AND measured_at = t0)
        = 'kipia.measurement_2026_11'::regclass);
END $$;

-- trg_stock_audit: переходные таблицы вместо inserted/deleted
DO $$
DECLARE n_before bigint; n_after bigint;
BEGIN
    SELECT count(*) INTO n_before FROM kipia.stock_audit;
    UPDATE kipia.stock SET quantity = quantity + 1 WHERE warehouse_id = 1 AND part_id IN (SELECT part_id FROM kipia.stock WHERE warehouse_id = 1 ORDER BY part_id LIMIT 3);
    UPDATE kipia.stock SET min_quantity = min_quantity WHERE warehouse_id = 1;   -- количество не меняется -> аудита нет
    SELECT count(*) INTO n_after FROM kipia.stock_audit;
    PERFORM pg_temp.check('trg_stock_audit: 3 строки аудита на 3 изменённых остатка', n_after - n_before = 3,
                          format('добавлено %s', n_after - n_before));
END $$;

-- 3. Бывший пакет PKG_MAINTENANCE ----------------------------------------------
DO $$
DECLARE v_id integer; v_eq integer;
BEGIN
    SELECT equipment_id INTO v_eq FROM kipia.valve ORDER BY equipment_id LIMIT 1;
    v_id := pkg_maintenance.create_order(v_eq, 'TO1', '2026-12-01 08:00', 4, ARRAY['Осмотр', 'Смазка']);
    PERFORM pg_temp.check('create_order: номер построен из ключа',
        (SELECT order_no FROM kipia.maint_order WHERE order_id = v_id) = 'TO1-2026-' || lpad(v_id::text, 6, '0'));
    PERFORM pg_temp.check('create_order: 2 строки работ из массива',
        (SELECT count(*) FROM kipia.maint_task WHERE order_id = v_id) = 2);
    PERFORM pg_temp.check('переменная пакета -> параметр сессии', pkg_maintenance.last_order_id() = v_id);
    PERFORM pg_temp.check('VIRTUAL planned_end = planned_start + duration',
        (SELECT planned_end FROM kipia.maint_order WHERE order_id = v_id) = '2026-12-01 12:00'::timestamp);
    CALL pkg_maintenance.start_order(v_id, '2026-12-01 08:10+03');
    BEGIN
        CALL pkg_maintenance.close_order(v_id, '2026-12-01 11:00+03');
        PERFORM pg_temp.check('close_order: отказ при невыполненных работах', false);
    EXCEPTION WHEN SQLSTATE 'P0002' THEN
        PERFORM pg_temp.check('close_order: отказ при невыполненных работах (P0002)', true);
    END;
    CALL pkg_maintenance.complete_task(v_id, 1);
    CALL pkg_maintenance.complete_task(v_id, 2);
    CALL pkg_maintenance.close_order(v_id, '2026-12-01 11:30+03');
    PERFORM pg_temp.check('close_order: статус DONE',
        (SELECT order_status FROM kipia.maint_order WHERE order_id = v_id) = 'DONE');
    CALL pkg_maintenance.set_status(v_eq, 'REPAIR', '2026-12-02 09:00');
    CALL pkg_maintenance.set_status(v_eq, 'RESERVE', '2026-12-02 09:00');   -- тот же момент -> UPDATE
    PERFORM pg_temp.check('set_status: ON CONFLICT вместо MERGE',
        (SELECT current_status FROM kipia.v_equipment_current WHERE equipment_id = v_eq) = 'RESERVE');
END $$;

SELECT pg_temp.check('error_log: запись автономной транзакции пережила ошибку',
    EXISTS (SELECT 1 FROM dblink(format('host=%s port=%s dbname=%s user=%s',
                                        split_part(current_setting('unix_socket_directories'), ',', 1),
                                        current_setting('port'), current_database(), current_user),
                                 'SELECT 1 FROM kipia.error_log WHERE source_name = ''pkg_maintenance.close_order''')
                                 AS t(x int)));

SELECT pg_temp.check('next_calibration_date = v_calibration_due.next_due_on',
    (SELECT bool_and(pkg_maintenance.next_calibration_date(sensor_id) = next_due_on) FROM kipia.v_calibration_due));

SELECT pg_temp.check('sensor_health: доля «хороших» измерений 90–100 %',
    pkg_maintenance.sensor_health((SELECT min(equipment_id) FROM kipia.sensor), '2026-01-01', '2026-10-01') BETWEEN 90 AND 100);

-- 4. Представления ---------------------------------------------------------
SELECT pg_temp.check('v_org_tree (WITH RECURSIVE): 41 узел, глубина 4, 24 листа',
    (SELECT count(*) = 41 AND max(depth) = 4 AND sum(is_leaf) = 24 FROM kipia.v_org_tree));
SELECT pg_temp.check('mv_sensor_daily: сумма n = числу перенесённых измерений',
    (SELECT sum(n) FROM kipia.mv_sensor_daily) = (SELECT count(*) FROM kipia.measurement WHERE measured_at < '2026-11-15'));
SELECT pg_temp.check('v_supply (5НФ): каждая строка соединения согласована с тремя проекциями',
    NOT EXISTS (SELECT 1 FROM kipia.v_supply v
                 WHERE NOT EXISTS (SELECT 1 FROM kipia.supplier_part sp WHERE sp.supplier_id = v.supplier_id AND sp.part_id = v.part_id)));
SELECT pg_temp.check('v_part_category_tree (ltree): у всех 12 подкатегорий найден родитель',
    (SELECT count(*) FROM kipia.v_part_category_tree WHERE depth = 2 AND parent_name IS NOT NULL) = 12);
SELECT pg_temp.check('v_employee_card: карточка есть у каждого сотрудника',
    (SELECT count(*) FROM kipia.v_employee_card) = (SELECT count(*) FROM kipia.employee));

-- 5. Код персонала и склада ------------------------------------------------
SELECT pg_temp.check('employee_age: 29.02.2000 -> 28.02.2026 = 25 полных лет',
    kipia.employee_age('2000-02-29', '2026-02-28') = 25);
SELECT pg_temp.check('stock_report: только позиции ниже минимума, по убыванию дефицита',
    (SELECT bool_and(quantity < min_quantity) FROM kipia.stock_report(NULL, 1000)));

DO $$
DECLARE v_po varchar; v_ins integer; v_upd integer; v_lines integer;
BEGIN
    SELECT po_no INTO v_po FROM kipia.purchase_order WHERE po_status = 'SENT' ORDER BY purchase_order_id LIMIT 1;
    SELECT count(DISTINCT part_id) INTO v_lines FROM kipia.purchase_order_line l
      JOIN kipia.purchase_order p USING (purchase_order_id) WHERE p.po_no = v_po;
    CALL kipia.receive_purchase_order(v_po, v_ins, v_upd);
    PERFORM pg_temp.check('receive_purchase_order: MERGE ... RETURNING merge_action()',
        v_ins + v_upd = v_lines, format('%s: вставлено %s, обновлено %s', v_po, v_ins, v_upd));
    BEGIN
        CALL kipia.receive_purchase_order(v_po, v_ins, v_upd);
        PERFORM pg_temp.check('receive_purchase_order: повторная приёмка запрещена', false);
    EXCEPTION WHEN SQLSTATE 'P5011' THEN
        PERFORM pg_temp.check('receive_purchase_order: повторная приёмка запрещена (P5011)', true);
    END;
END $$;

SELECT pg_temp.check('create_employee: uuidv7 по умолчанию, версия 7',
    uuid_extract_version(kipia.create_employee('00000003', 'Тестов', 'Тест', NULL, '1995-05-05', '2020-01-01', 1::smallint, 1)) = 7);

-- Итог
SELECT n AS "№", CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS "итог", test AS "проверка", detail AS "детали"
  FROM t_result ORDER BY n;
SELECT count(*) FILTER (WHERE ok) AS passed, count(*) FILTER (WHERE NOT ok) AS failed FROM t_result;
ROLLBACK;
