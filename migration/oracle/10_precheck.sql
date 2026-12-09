-- =====================================================================
--  Предмиграционные проверки на стороне Oracle (схема KIPIA).
--  Каждая строка результата — решение, принятое в целевой схеме, и
--  факт, который это решение обосновывает. Все «нарушений» должны быть 0.
--  Запуск: sqlplus -s kipia/Kipia_2026@//localhost:1521/FREEPDB1 @10_precheck.sql
-- =====================================================================
SET PAGESIZE 100 LINESIZE 200 FEEDBACK OFF
COLUMN check_name FORMAT A72
COLUMN violations FORMAT 999999999

SELECT 'DATE -> date: даты без времени (объекты, оборудование, поверки, сотрудники)' AS check_name,
       (SELECT COUNT(*) FROM facility    WHERE commissioned_on <> TRUNC(commissioned_on))
     + (SELECT COUNT(*) FROM equipment   WHERE installed_on    <> TRUNC(installed_on))
     + (SELECT COUNT(*) FROM calibration WHERE calibrated_on   <> TRUNC(calibrated_on))
     + (SELECT COUNT(*) FROM employee    WHERE birth_date <> TRUNC(birth_date) OR hire_date <> TRUNC(hire_date))
     + (SELECT COUNT(*) FROM employee_qualification WHERE issued_on <> TRUNC(issued_on) OR expires_on <> TRUNC(expires_on))
       AS violations FROM dual
UNION ALL
-- в PostgreSQL '' и NULL различаются; в Oracle пустых строк не бывает,
-- но приложение могло хранить пробел как «пусто»
SELECT 'Строки из одних пробелов (станут непустыми значениями)',
       (SELECT COUNT(*) FROM org_unit   WHERE TRIM(unit_name) IS NULL)
     + (SELECT COUNT(*) FROM facility   WHERE TRIM(facility_name) IS NULL)
     + (SELECT COUNT(*) FROM maint_task WHERE TRIM(task_text) IS NULL)
     + (SELECT COUNT(*) FROM employee   WHERE TRIM(middle_name) IS NULL AND middle_name IS NOT NULL) FROM dual
UNION ALL
SELECT 'UNIQUE(parent_id, unit_name): повторы среди корней (NULLS NOT DISTINCT)',
       COUNT(*) - COUNT(DISTINCT unit_name) FROM org_unit WHERE parent_id IS NULL
UNION ALL
SELECT 'GUID в нижнем регистре (uuid в PG регистр не хранит)',
       (SELECT COUNT(*) FROM employee WHERE employee_id <> LOWER(employee_id))
     + (SELECT COUNT(*) FROM calibration WHERE performed_by <> LOWER(performed_by)) FROM dual
UNION ALL
SELECT 'NUMBER(1) DONE_FLAG / IS_ACTIVE только 0/1 (-> boolean)',
       (SELECT COUNT(*) FROM maint_task WHERE done_flag NOT IN (0, 1))
     + (SELECT COUNT(*) FROM employee WHERE is_active NOT IN (0, 1)) FROM dual
UNION ALL
SELECT 'Интервал наряда меньше 100 суток (interval day(2))',
       COUNT(*) FROM maint_order WHERE EXTRACT(DAY FROM planned_duration) >= 100
UNION ALL
SELECT 'Измерения за пределами секций PG 2025-2027 (попадут в DEFAULT)',
       COUNT(*) FROM measurement
        WHERE measured_at < TIMESTAMP '2025-01-01 00:00:00' OR measured_at >= TIMESTAMP '2028-01-01 00:00:00'
UNION ALL
SELECT 'Путь категории не приводится к ltree (метки — только числа)',
       COUNT(*) FROM part_category WHERE NOT REGEXP_LIKE(category_node, '^(/[0-9]+)+/$')
UNION ALL
SELECT 'E-mail совпадают без учёта регистра (ci-коллация в PG не примет)',
       COUNT(*) - COUNT(DISTINCT UPPER(email)) FROM employee WHERE email IS NOT NULL
UNION ALL
SELECT 'Отсутствия пересекаются (EXCLUDE в PG не даст загрузить)',
       COUNT(*) FROM employee_absence a JOIN employee_absence b
         ON a.employee_id = b.employee_id AND a.absence_id < b.absence_id
        AND a.starts_at < b.ends_at AND b.starts_at < a.ends_at
UNION ALL
SELECT 'Ограничения выключены или не проверены (NOT VALIDATED)',
       COUNT(*) FROM user_constraints
        WHERE table_name NOT LIKE 'BIN$%' AND (status <> 'ENABLED' OR validated <> 'VALIDATED')
UNION ALL
SELECT 'Объекты в статусе INVALID',
       COUNT(*) FROM user_objects WHERE status <> 'VALID';

-- Инвентаризация для отчёта: что придётся переносить
SELECT object_type, COUNT(*) AS n
  FROM user_objects
 WHERE object_type NOT IN ('INDEX PARTITION', 'TABLE PARTITION', 'LOB', 'LOB PARTITION')
 GROUP BY object_type
 ORDER BY object_type;
EXIT
