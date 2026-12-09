-- =====================================================================
--  Служебная схема migr (создаётся в каждой из трёх целевых баз): функции, которые используются при миграции
--  данных (перенос из текстовой staging-таблицы в целевую с приведением
--  типов, проверки «без потерь», пост-обработка последовательностей).
-- =====================================================================
\set ON_ERROR_STOP on

-- Строгое приведение Oracle DATE к date: время обязано быть 00:00:00,
-- иначе это потеря данных и миграция должна остановиться.
CREATE OR REPLACE FUNCTION migr.to_date_strict(v text)
RETURNS date
LANGUAGE plpgsql IMMUTABLE STRICT AS
$$
DECLARE
    ts timestamp := v::timestamp;
BEGIN
    IF ts <> date_trunc('day', ts) THEN
        RAISE EXCEPTION 'Потеря времени при приведении % к date', v
              USING ERRCODE = 'data_exception';
    END IF;
    RETURN ts::date;
END;
$$;

-- hierarchyid в текстовой форме '/1/2/' -> ltree '1.2'
CREATE OR REPLACE FUNCTION migr.hierarchyid_to_ltree(v text)
RETURNS ltree
LANGUAGE sql IMMUTABLE STRICT AS
$$ SELECT text2ltree(translate(btrim(v, '/'), '/', '.')) $$;

-- Перенос строк из staging-таблицы (все столбцы text) в целевую.
-- Столбцы сопоставляются по имени, тип берётся из каталога целевой таблицы.
CREATE OR REPLACE FUNCTION migr.insert_from_text_stage(p_target regclass, p_stage regclass)
RETURNS bigint
LANGUAGE plpgsql AS
$$
DECLARE
    v_cols  text;
    v_exprs text;
    v_n     bigint;
BEGIN
    SELECT string_agg(quote_ident(t.attname), ', ' ORDER BY s.attnum),
           string_agg(
               CASE
                   WHEN format_type(t.atttypid, NULL) = 'date'
                        THEN format('migr.to_date_strict(%I)', t.attname)
                   WHEN format_type(t.atttypid, NULL) = 'ltree'
                        THEN format('migr.hierarchyid_to_ltree(%I)', t.attname)
                   -- Строки не приводим явно: явный ::varchar(12) или ::char в PostgreSQL
                   -- МОЛЧА обрезает значение, а присваивание text -> varchar(12) при
                   -- переполнении выдаёт ошибку. Нужна ошибка, а не потеря данных.
                   WHEN t.atttypid IN ('text'::regtype, 'varchar'::regtype, 'bpchar'::regtype)
                        THEN quote_ident(t.attname)
                   -- Остальные типы — к базовому типу без модификатора
                   ELSE format('%I::%s', t.attname, format_type(t.atttypid, NULL))
               END, ', ' ORDER BY s.attnum)
      INTO v_cols, v_exprs
      FROM pg_attribute s
      JOIN pg_attribute t
        ON t.attrelid = p_target AND t.attname = s.attname AND NOT t.attisdropped
     WHERE s.attrelid = p_stage AND s.attnum > 0 AND NOT s.attisdropped;

    IF v_cols IS NULL THEN
        RAISE EXCEPTION 'Нет общих столбцов у % и %', p_target, p_stage;
    END IF;

    EXECUTE format('INSERT INTO %s (%s) OVERRIDING SYSTEM VALUE SELECT %s FROM %s',
                   p_target, v_cols, v_exprs, p_stage);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    RAISE NOTICE '% <- % строк', p_target, v_n;
    RETURN v_n;
END;
$$;

-- Секции measurement по месяцам на заданный период
CREATE OR REPLACE FUNCTION migr.ensure_measurement_partitions(p_from date, p_to date)
RETURNS integer
LANGUAGE plpgsql AS
$$
DECLARE
    d date := date_trunc('month', p_from);
    n integer := 0;
    part text;
BEGIN
    WHILE d < p_to LOOP
        part := format('measurement_%s', to_char(d, 'YYYY_MM'));
        IF to_regclass('kipia.' || part) IS NULL THEN
            EXECUTE format(
                'CREATE TABLE kipia.%I PARTITION OF kipia.measurement
                     FOR VALUES FROM (%L) TO (%L)',
                part, d::timestamp AT TIME ZONE 'UTC', (d + interval '1 month')::timestamp AT TIME ZONE 'UTC');
            n := n + 1;
        END IF;
        d := d + interval '1 month';
    END LOOP;
    RETURN n;
END;
$$;

-- После загрузки с явными ключами: продолжить identity с max+1,
-- обновить материализованные представления, собрать статистику.
CREATE OR REPLACE PROCEDURE migr.post_load()
LANGUAGE plpgsql AS
$$
DECLARE
    r record;
    v_max bigint;
BEGIN
    FOR r IN
        SELECT n.nspname, c.relname, a.attname,
               pg_get_serial_sequence(format('%I.%I', n.nspname, c.relname), a.attname) AS seq
          FROM pg_attribute a
          JOIN pg_class c     ON c.oid = a.attrelid
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE a.attidentity <> '' AND n.nspname = 'kipia' AND c.relkind IN ('r', 'p')
    LOOP
        EXECUTE format('SELECT max(%I) FROM %I.%I', r.attname, r.nspname, r.relname) INTO v_max;
        IF v_max IS NOT NULL THEN
            PERFORM setval(r.seq, v_max, true);
        END IF;
    END LOOP;

    FOR r IN SELECT schemaname, matviewname FROM pg_matviews WHERE schemaname = 'kipia' LOOP
        EXECUTE format('REFRESH MATERIALIZED VIEW %I.%I', r.schemaname, r.matviewname);
    END LOOP;
    COMMIT;
    ANALYZE;
END;
$$;

-- Проверка внешних ключей после загрузки с session_replication_role = replica
-- (в этом режиме FK-триггеры не срабатывают, CHECK/UNIQUE/NOT NULL — работают).
-- Возвращает число «висячих» ссылок по каждому FK; ожидается 0 везде.
CREATE OR REPLACE FUNCTION migr.check_foreign_keys()
RETURNS TABLE (constraint_name name, child regclass, parent regclass, orphans bigint)
LANGUAGE plpgsql AS
$$
DECLARE
    r record;
    v_join text;
    v_notnull text;
BEGIN
    FOR r IN
        SELECT c.conname, c.conrelid, c.confrelid, c.conkey, c.confkey
          FROM pg_constraint c
          JOIN pg_namespace n ON n.oid = c.connamespace
         WHERE c.contype = 'f' AND n.nspname = 'kipia'
           AND c.conparentid = 0                      -- без копий FK на секциях
         ORDER BY c.conrelid::regclass::text, c.conname
    LOOP
        SELECT string_agg(format('p.%I = c.%I', pa.attname, ca.attname), ' AND '),
               string_agg(format('c.%I IS NOT NULL', ca.attname), ' AND ')
          INTO v_join, v_notnull
          FROM unnest(r.conkey, r.confkey) AS k(ck, pk)
          JOIN pg_attribute ca ON ca.attrelid = r.conrelid  AND ca.attnum = k.ck
          JOIN pg_attribute pa ON pa.attrelid = r.confrelid AND pa.attnum = k.pk;
        constraint_name := r.conname;
        child := r.conrelid;
        parent := r.confrelid;
        EXECUTE format('SELECT count(*) FROM %s c WHERE %s AND NOT EXISTS (SELECT 1 FROM %s p WHERE %s)',
                       r.conrelid::regclass, v_notnull, r.confrelid::regclass, v_join)
           INTO orphans;
        RETURN NEXT;
    END LOOP;
END;
$$;

-- Включение/отключение ВСЕХ триггеров (включая системные триггеры внешних ключей)
-- на всех таблицах и секциях схемы. Используется на время переноса данных:
-- триггер тревог не должен срабатывать повторно, а порядок загрузки таблиц
-- не должен зависеть от внешних ключей. После загрузки FK проверяются
-- функцией migr.check_foreign_keys().
CREATE OR REPLACE PROCEDURE migr.set_triggers(p_schema text, p_enable boolean)
LANGUAGE plpgsql AS
$$
DECLARE
    r record;
BEGIN
    FOR r IN SELECT c.oid::regclass AS rel
               FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
              WHERE n.nspname = p_schema AND c.relkind IN ('r', 'p')
    LOOP
        EXECUTE format('ALTER TABLE %s %s TRIGGER ALL', r.rel, CASE WHEN p_enable THEN 'ENABLE' ELSE 'DISABLE' END);
    END LOOP;
END;
$$;

-- Очистка всех таблиц схемы перед (повторным) переносом данных:
-- этап переноса можно повторять, в том числе для замеров скорости.
CREATE OR REPLACE PROCEDURE migr.truncate_schema(p_schema text)
LANGUAGE plpgsql AS
$$
DECLARE
    v_list text;
BEGIN
    SELECT string_agg(c.oid::regclass::text, ', ')
      INTO v_list
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = p_schema AND c.relkind IN ('r', 'p') AND NOT c.relispartition;
    IF v_list IS NOT NULL THEN
        EXECUTE 'TRUNCATE ' || v_list || ' RESTART IDENTITY CASCADE';
    END IF;
END;
$$;

-- Сводка по перенесённым таблицам: точное число строк и размер на диске
-- (с индексами) — для расчёта скорости переноса (строк/с, МБ/с).
CREATE OR REPLACE FUNCTION migr.table_stats(p_schema text DEFAULT 'kipia')
RETURNS TABLE (table_name text, n_rows bigint, total_bytes bigint)
LANGUAGE plpgsql AS
$$
DECLARE
    r record;
BEGIN
    FOR r IN SELECT c.oid, c.relname
               FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
              WHERE n.nspname = p_schema AND c.relkind IN ('r', 'p') AND NOT c.relispartition
              ORDER BY c.relname
    LOOP
        table_name := r.relname;
        EXECUTE format('SELECT count(*) FROM %s', r.oid::regclass) INTO n_rows;
        -- у секционированной таблицы данные лежат в секциях: суммируем дерево секций
        SELECT coalesce(sum(pg_total_relation_size(t.relid)), 0)::bigint INTO total_bytes
          FROM pg_partition_tree(r.oid) t;
        IF total_bytes = 0 THEN
            total_bytes := pg_total_relation_size(r.oid);
        END IF;
        RETURN NEXT;
    END LOOP;
END;
$$;
