-- =====================================================================
--  Предмиграционные проверки на стороне MySQL (база kipia).
--  Каждая строка — решение в целевой схеме и факт, который его обосновывает.
--  Ожидается 0 во всех строках.
--  Запуск: mysql -uroot -p kipia < 10_precheck.sql
-- =====================================================================
USE kipia;
SET NAMES utf8mb4;

SELECT 'TIME planned_duration: длительность положительна и меньше 100 суток' AS check_name,
       COUNT(*) AS violations FROM maint_order WHERE planned_duration <= '00:00:00' OR planned_duration >= '838:00:00'
UNION ALL
-- «нулевые» даты 0000-00-00 сервер в строгом режиме не принимает; проверяем диапазон
SELECT 'Даты вне диапазона 1900-2100 (подозрение на «нулевые» даты)',
       (SELECT COUNT(*) FROM facility WHERE YEAR(commissioned_on) NOT BETWEEN 1900 AND 2100)
     + (SELECT COUNT(*) FROM employee WHERE YEAR(birth_date) NOT BETWEEN 1900 AND 2100 OR YEAR(hire_date) NOT BETWEEN 1900 AND 2100)
UNION ALL
SELECT 'TINYINT(1) done_flag / is_active только 0/1 (-> boolean)',
       (SELECT COUNT(*) FROM maint_task WHERE done_flag NOT IN (0, 1))
     + (SELECT COUNT(*) FROM employee WHERE is_active NOT IN (0, 1))
UNION ALL
SELECT 'GUID в нижнем регистре (uuid в PG регистр не хранит)',
       (SELECT COUNT(*) FROM employee WHERE CAST(employee_id AS BINARY) <> CAST(LOWER(employee_id) AS BINARY))
     + (SELECT COUNT(*) FROM calibration WHERE CAST(performed_by AS BINARY) <> CAST(LOWER(performed_by) AS BINARY))
UNION ALL
SELECT 'Пустые строки '''' (в PG останутся пустыми, не NULL)',
       (SELECT COUNT(*) FROM employee WHERE middle_name = '' OR email = '')
UNION ALL
SELECT 'Корни оргструктуры с одинаковым именем (в PG — UNIQUE NULLS NOT DISTINCT)',
       (SELECT COUNT(*) - COUNT(DISTINCT unit_name) FROM org_unit WHERE parent_id IS NULL)
UNION ALL
SELECT 'Отсутствия пересекаются (EXCLUDE в PG не даст загрузить)',
       (SELECT COUNT(*) FROM employee_absence a JOIN employee_absence b
          ON a.employee_id = b.employee_id AND a.absence_id < b.absence_id
         AND a.starts_at < b.ends_at AND b.starts_at < a.ends_at)
UNION ALL
SELECT 'Путь категории не приводится к ltree',
       (SELECT COUNT(*) FROM part_category WHERE NOT REGEXP_LIKE(category_node, '^(/[0-9]+)+/$'));

-- Загрузка шла с foreign_key_checks = 0: MySQL не перепроверяет ссылки при
-- включении проверок, поэтому «висячие» ссылки ищем явно по каждому FK.
DROP PROCEDURE IF EXISTS tmp_check_fk;
DELIMITER $$
CREATE PROCEDURE tmp_check_fk()
BEGIN
    DECLARE v_done INT DEFAULT 0;
    DECLARE v_sql TEXT;
    DECLARE cur CURSOR FOR
        SELECT CONCAT('SELECT ''FK ', rc.table_name, '.', rc.constraint_name, ''' AS fk, COUNT(*) AS orphans FROM `',
                      rc.table_name, '` c WHERE ',
                      GROUP_CONCAT(CONCAT('c.`', k.column_name, '` IS NOT NULL') SEPARATOR ' AND '),
                      ' AND NOT EXISTS (SELECT 1 FROM `', rc.referenced_table_name, '` p WHERE ',
                      GROUP_CONCAT(CONCAT('p.`', k.referenced_column_name, '` = c.`', k.column_name, '`') SEPARATOR ' AND '),
                      ')')
          FROM information_schema.referential_constraints rc
          JOIN information_schema.key_column_usage k
            ON k.constraint_schema = rc.constraint_schema AND k.constraint_name = rc.constraint_name
           AND k.table_name = rc.table_name
         WHERE rc.constraint_schema = 'kipia'
         GROUP BY rc.table_name, rc.constraint_name, rc.referenced_table_name;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = 1;
    DROP TEMPORARY TABLE IF EXISTS tmp_fk;
    CREATE TEMPORARY TABLE tmp_fk (fk VARCHAR(200), orphans BIGINT);
    OPEN cur;
    l: LOOP
        FETCH cur INTO v_sql;
        IF v_done THEN LEAVE l; END IF;
        SET @q = CONCAT('INSERT INTO tmp_fk ', v_sql);
        PREPARE s FROM @q;
        EXECUTE s;
        DEALLOCATE PREPARE s;
    END LOOP;
    CLOSE cur;
    SELECT 'Внешние ключи: «висячие» ссылки после загрузки' AS check_name, COALESCE(SUM(orphans), 0) AS violations,
           COUNT(*) AS fk_checked FROM tmp_fk;
END $$
DELIMITER ;
CALL tmp_check_fk();
DROP PROCEDURE tmp_check_fk;

-- Инвентаризация для отчёта
SELECT 'TABLE' AS object_type, COUNT(*) AS n FROM information_schema.tables WHERE table_schema = 'kipia' AND table_type = 'BASE TABLE'
UNION ALL SELECT 'VIEW', COUNT(*) FROM information_schema.views WHERE table_schema = 'kipia'
UNION ALL SELECT 'TRIGGER', COUNT(*) FROM information_schema.triggers WHERE trigger_schema = 'kipia'
UNION ALL SELECT routine_type, COUNT(*) FROM information_schema.routines WHERE routine_schema = 'kipia' GROUP BY routine_type
UNION ALL SELECT 'CHECK', COUNT(*) FROM information_schema.check_constraints WHERE constraint_schema = 'kipia'
UNION ALL SELECT 'FOREIGN KEY', COUNT(*) FROM information_schema.referential_constraints WHERE constraint_schema = 'kipia';
