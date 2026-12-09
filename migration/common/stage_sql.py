#!/usr/bin/env python3
"""
Перенос строк из промежуточной (staging) схемы в выверенную схему kipia.

pgloader переносит таблицу источника «как есть» (свои правила типов, имена
в нижнем регистре: EmployeeId -> employeeid) в схему stg_mysql / stg_mssql,
а этот модуль строит INSERT ... SELECT в целевые таблицы с явным
приведением каждого столбца по его виду (kind) из generator/spec.py.
Сопоставление берётся из той же спецификации, что и генератор с валидатором,
поэтому разойтись с ними не может.

  python3 stage_sql.py mysql > ../mysql/20_stage_to_target.sql
  python3 stage_sql.py mssql > ../mssql/20_stage_to_target.sql

Диалекты:
  text   — все столбцы staging-таблицы text, значения в формате файлов MySQL
  mysql  — staging, созданный pgloader из MySQL
  mssql  — staging, созданный pgloader из MS SQL
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "generator"))
from spec import DATA_TABLES, T, C  # noqa: E402


def stage_col(c: C, dialect: str) -> str:
    return c.ms.lower() if dialect == "mssql" else c.name


def cast(c: C, x: str, dialect: str) -> str:
    k = c.kind
    if k == "int":
        return f"{x}::bigint"
    if k in ("num", "money"):
        return f"{x}::numeric"
    if k == "float":
        return f"{x}::double precision"
    if k in ("str", "char", "clob"):
        return f"{x}::text"
    if k == "bool":                               # '1'/'0', 't'/'f', boolean, bit
        return f"({x})::text IN ('1', 't', 'true')"
    if k == "uuid":
        return f"{x}::text::uuid"
    if k == "d":
        return f"{x}::date"
    if k == "ts":
        return f"{x}::timestamp"
    if k == "ts_utc":                             # «UTC по соглашению» -> момент времени
        return f"{x}::timestamp AT TIME ZONE 'UTC'"
    if k == "tstz":
        return f"{x}::timestamptz"
    if k == "interval":
        if dialect == "mssql":                    # в SQL Server длительность хранится в минутах
            return f"make_interval(mins => {x}::int)"
        return f"{x}::interval"                   # MySQL TIME '36:00:00'
    if k == "json":
        return f"{x}::jsonb"
    if k == "xml":
        return f"{x}::xml"
    if k == "blobhex":
        return f"decode({x}, 'hex')" if dialect == "text" else f"{x}::bytea"
    if k == "hier":
        return f"migr.hierarchyid_to_ltree({x}::text)"
    raise ValueError(k)


def select_from_stage(t: T, dialect: str, src: str) -> str:
    cols = ", ".join(c.name for c in t.cols)
    exprs = []
    for c in t.cols:
        x = stage_col(c, dialect)
        if dialect == "mssql" and t.name == "part_category" and c.name == "category_node":
            x = "nodepath"                        # hierarchyid выгружен текстом через представление
        exprs.append(cast(c, x, dialect))
    return (f"INSERT INTO {t.pg_name} ({cols}) OVERRIDING SYSTEM VALUE\n"
            f"SELECT {', '.join(exprs)}\n  FROM {src}")


def stage_table(t: T, dialect: str, schema: str) -> str:
    if dialect == "mssql":
        return f"{schema}.vpartcategoryexport" if t.name == "part_category" else f"{schema}.{t.ms.lower()}"
    return f"{schema}.{t.name}"


def script(dialect: str) -> str:
    schema = f"stg_{dialect}"
    out = [f"-- Сгенерировано migration/common/stage_sql.py — не редактировать вручную.",
           f"-- {schema} (результат pgloader) -> kipia (выверенная схема).",
           "\\set ON_ERROR_STOP on",
           "SET timezone = 'UTC';",
           "SET client_min_messages = warning;",
           "-- Триггеры (тревоги, аудит) и FK-триггеры на время переноса выключены",
           "-- (migr.set_triggers); FK проверяются после переноса migr.check_foreign_keys().",
           "\\timing on"]
    for t in DATA_TABLES:
        if dialect == "mssql" and t.name in ("part_category", "facility"):
            # hierarchyid pgloader не читает: категории переносит единый загрузчик
            # (uniload.py --tables part_category) прямо в kipia
            continue
        out.append(f"\\echo == {t.pg_name}")
        out.append(select_from_stage(t, dialect, stage_table(t, dialect, schema)) + ";")
    out += ["\\timing off",
            "-- staging больше не нужен",
            f"DROP SCHEMA {schema} CASCADE;"]
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    print(script(sys.argv[1]), end="")
