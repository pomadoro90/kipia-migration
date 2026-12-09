-- =====================================================================
--  Цель: PostgreSQL 18. Для каждого источника — своя база с одинаковой
--  выверенной схемой kipia:
--     kipia_oracle  <- Oracle  (схема KIPIA)
--     kipia_mysql   <- MySQL   (база kipia)
--     kipia_mssql   <- MS SQL  (база Kipia, схема dbo)
--  Одинаковая цель — условие честного сравнения скорости переноса.
--  Запуск: psql -U postgres -v db=kipia_oracle -v ON_ERROR_STOP=1 -f 00_database.sql
-- =====================================================================
\if :{?db}
\else
  \set db kipia_oracle
\endif
DROP DATABASE IF EXISTS :"db" WITH (FORCE);
CREATE DATABASE :"db"
    ENCODING 'UTF8'
    LOCALE_PROVIDER icu
    ICU_LOCALE 'ru-RU'
    LOCALE 'C.UTF-8'
    TEMPLATE template0;

\connect :"db"

-- Расширения из стандартной поставки (contrib)
CREATE EXTENSION IF NOT EXISTS btree_gist;   -- EXCLUDE по uuid + диапазону
CREATE EXTENSION IF NOT EXISTS ltree;        -- замена hierarchyid / материализованного пути
CREATE EXTENSION IF NOT EXISTS dblink;       -- эмуляция автономной транзакции

-- Регистронезависимое сравнение, как Cyrillic_General_CI_AS в MS SQL и
-- utf8mb4_0900_as_ci в MySQL. Недетерминированная ICU-коллация:
-- 'Ivanov' = 'ivanov' в UNIQUE и в WHERE; с PostgreSQL 18 с ней работает и LIKE.
CREATE COLLATION IF NOT EXISTS ci (provider = icu, locale = 'und-u-ks-level2', deterministic = false);

CREATE SCHEMA kipia;
CREATE SCHEMA pkg_maintenance;   -- бывший пакет PKG_MAINTENANCE / процедуры maint_*
CREATE SCHEMA migr;              -- служебные функции миграции

SELECT format('ALTER DATABASE %I SET search_path = kipia, public', current_database()) \gexec
SELECT format('ALTER DATABASE %I SET timezone = %L', current_database(), 'Europe/Moscow') \gexec
