-- =====================================================================
--  Источник: Oracle Database 23ai Free — схема (пользователь) KIPIA
--  Запуск: sqlplus system/<пароль>@//localhost:1521/FREEPDB1 @00_create_user.sql
-- =====================================================================
WHENEVER SQLERROR CONTINUE
DROP USER kipia CASCADE;
WHENEVER SQLERROR EXIT SQL.SQLCODE

CREATE USER kipia IDENTIFIED BY "Kipia_2026"
  DEFAULT TABLESPACE users
  QUOTA UNLIMITED ON users;

GRANT CREATE SESSION, CREATE TABLE, CREATE VIEW, CREATE MATERIALIZED VIEW,
      CREATE SEQUENCE, CREATE PROCEDURE, CREATE TRIGGER, CREATE SYNONYM,
      CREATE TYPE TO kipia;
-- для ora2pg: чтение словаря данных
GRANT SELECT_CATALOG_ROLE TO kipia;
EXIT
