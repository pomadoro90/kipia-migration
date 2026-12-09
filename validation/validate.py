#!/usr/bin/env python3
"""
Валидация миграции «источник -> PostgreSQL» для каждого из трёх источников.

Команды:
  counts     число строк: источник vs цель
  checksums  контрольная сумма содержимого каждой таблицы: источник vs цель
             (сумма md5 нормализованных строк — не зависит от порядка строк
             и от правил сортировки/коллаций разных СУБД)
  keys       сохранение нормализации: множество потенциальных ключей
             (PK + UNIQUE + уникальные индексы) каждой таблицы — из каталога
             исходной СУБД и из каталога PostgreSQL
  all        всё перечисленное; код возврата 0, только если всё совпало
  cross      сравнение трёх целевых баз между собой (kipia_oracle, kipia_mysql,
             kipia_mssql): три независимые миграции должны дать одинаковые данные

  python3 validate.py all --source oracle|mysql|mssql [--report validation/report_<src>.md]
  python3 validate.py cross [--report validation/report_cross.md]

Параметры подключения — переменные окружения (см. docker-compose.yml).
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import re
import subprocess
import time
import sys
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "generator"))
from spec import TABLES, TARGET_DB, SOURCES, T, C, snake  # noqa: E402
sys.path.insert(0, str(ROOT / "migration" / "common"))
import pretty  # noqa: E402
from pretty import BOLD, DIM, GREEN, RED, RESET  # noqa: E402

VERBOSE = os.environ.get("VERBOSE") == "1"
STATS: list = []          # строки итоговой таблицы

csv.field_size_limit(10 ** 9)
UTC = timezone.utc


# ===========================================================================
# Нормализация значений: одно и то же значение из любой СУБД -> одна строка
# ===========================================================================
def _dec(v) -> str:
    d = Decimal(str(v)).normalize()
    return format(d, "f") if d == d.to_integral() else str(d)


def _iso_dt(v) -> str:
    if isinstance(v, datetime):
        if v.tzinfo is not None:
            v = v.astimezone(UTC).replace(tzinfo=None)
        if v.hour == v.minute == v.second == 0 and v.microsecond == 0:
            return v.date().isoformat()
        return v.replace(microsecond=0).isoformat(sep=" ")
    if isinstance(v, date):
        return v.isoformat()
    s = str(v).strip().replace("T", " ")
    m = re.match(r"^(\d{4}-\d{2}-\d{2})(?: (\d{2}:\d{2}:\d{2})(?:\.\d+)?)?\s*([+-]\d{2}:?\d{2})?$", s)
    if not m:
        raise ValueError(f"не дата/время: {v!r}")
    d, t, off = m.groups()
    if t is None:
        return d
    dt = datetime.fromisoformat(f"{d} {t}")
    if off:
        off = off if ":" in off else off[:3] + ":" + off[3:]
        dt = datetime.fromisoformat(f"{d} {t}{off}").astimezone(UTC).replace(tzinfo=None)
    return _iso_dt(dt)


def _interval_seconds(v) -> str:
    if isinstance(v, timedelta):
        return str(int(v.total_seconds()))
    s = str(v)
    if re.fullmatch(r"-?\d+(\.0+)?", s):        # уже секунды (extract(epoch ...))
        return str(int(float(s)))
    m = re.match(r"^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$", s)
    if m:
        d, h, mi, se = (int(x or 0) for x in m.groups())
        return str(d * 86400 + h * 3600 + mi * 60 + se)
    raise ValueError(f"не интервал: {v!r}")


def _json_canon(o):
    """Канонический вид JSON-значения: числа — int/float независимо от источника."""
    if isinstance(o, dict):
        return {str(k): _json_canon(x) for k, x in o.items()}
    if isinstance(o, (list, tuple)):
        return [_json_canon(x) for x in o]
    if isinstance(o, bool) or o is None or isinstance(o, str):
        return o
    if isinstance(o, (int, float, Decimal)):
        d = Decimal(str(o))
        return int(d) if d == d.to_integral_value() else float(d)
    if hasattr(o, "isoformat"):
        return o.isoformat()
    return str(o)


def norm(v, kind: str):
    """Нормализованное строковое представление значения столбца."""
    if v is None:
        return None
    if isinstance(v, memoryview):
        v = bytes(v)
    if kind in ("int",):
        return str(int(v))
    if kind in ("num", "money"):
        return _dec(v)
    if kind == "float":
        return repr(round(float(v), 4))
    if kind == "char":
        return str(v).rstrip()
    if kind == "bool":
        if isinstance(v, str):
            return "t" if v.strip().lower() in ("1", "t", "true") else "f"
        return "t" if v else "f"
    if kind == "uuid":
        return str(v).lower()
    if kind in ("date", "d", "ts", "ts_utc", "tstz"):
        return _iso_dt(v)
    if kind == "interval":
        return _interval_seconds(v)
    if kind == "json":
        # Oracle 23ai/26ai отдаёт столбец JSON (и CLOB ... IS JSON) уже разобранным:
        # dict/list, числа — Decimal. PostgreSQL отдаёт jsonb текстом.
        # Приводим обе стороны к одному каноническому виду.
        if isinstance(v, (bytes, bytearray)):
            v = bytes(v).decode("utf-8")
        if isinstance(v, str):
            v = json.loads(v, parse_float=Decimal)
        return json.dumps(_json_canon(v), sort_keys=True, ensure_ascii=False)
    if kind == "xml":
        return re.sub(r">\s+<", "><", str(v).strip())
    if kind == "blobhex":
        if isinstance(v, (bytes, bytearray)):
            return bytes(v).hex()
        s = str(v)
        return s[2:].lower() if s.startswith("\\x") else s.lower()
    if kind == "hier":                                  # ltree '1.2' и hierarchyid '/1/2/'
        s = str(v)
        return s if s.startswith("/") else "/" + s.replace(".", "/") + "/"
    return str(v)


def row_digest(values) -> int:
    payload = "\x1f".join("\x00" if v is None else v for v in values)
    return int.from_bytes(hashlib.md5(payload.encode("utf-8")).digest(), "big")


class Acc:
    """Сумма md5 по модулю 2^128 + число строк: не зависит от порядка."""
    MOD = 1 << 128

    def __init__(self):
        self.n = 0
        self.s = 0

    def add(self, values):
        self.n += 1
        self.s = (self.s + row_digest(values)) % self.MOD

    @property
    def hex(self):
        return f"{self.s:032x}"




# ===========================================================================
# Выражения SELECT по диалектам (приведение «трудных» типов на стороне СУБД)
# ===========================================================================
def pg_expr(c: C) -> str:
    n = c.name
    if c.kind in ("ts_utc", "tstz"):
        return f"to_char({n} AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS')"
    if c.kind == "interval":
        return f"extract(epoch FROM {n})::bigint"
    if c.kind in ("json", "hier", "xml"):
        return f"{n}::text"
    if c.kind == "blobhex":
        return f"encode({n}, 'hex')"
    if c.kind == "float":
        return f"{n}::text"          # без потери знаков, округление — в norm()
    return n


def ora_expr(c: C) -> str:
    n = c.name.upper()
    if c.kind == "tstz":
        return f"TO_CHAR(SYS_EXTRACT_UTC({n}), 'YYYY-MM-DD HH24:MI:SS')"
    if c.kind == "xml":
        return f"CASE WHEN {n} IS NULL THEN NULL ELSE XMLSERIALIZE(CONTENT {n} AS CLOB) END"
    if c.kind == "float":
        return f"TO_CHAR({n}, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''')"
    return n


def my_expr(c: C) -> str:
    n = f"`{c.name}`"
    if c.kind in ("ts", "ts_utc", "tstz"):
        return f"DATE_FORMAT({n}, '%Y-%m-%d %H:%i:%s')"
    if c.kind == "interval":
        return f"TIME_TO_SEC({n})"
    if c.kind == "blobhex":
        return f"LOWER(HEX({n}))"
    if c.kind == "json":
        return f"CAST({n} AS CHAR)"
    return n


def ms_expr(c: C) -> str:
    n = f"[{c.ms}]"
    if c.kind == "tstz":
        return f"CONVERT(varchar(19), SWITCHOFFSET({n}, '+00:00'), 120)"
    if c.kind == "hier":
        return f"{n}.ToString()"
    if c.kind == "uuid":
        return f"LOWER(CONVERT(varchar(36), {n}))"
    if c.kind in ("ts", "ts_utc", "d"):
        return f"CONVERT(varchar(19), {n}, 120)"
    if c.kind == "interval":
        return f"{n} * 60"                         # минуты -> секунды
    if c.kind == "xml":
        return f"CONVERT(nvarchar(max), {n})"
    return n


# ===========================================================================
# Подключения
# ===========================================================================
class PG:
    def __init__(self, dbname: str):
        self.dsn = (f"host={os.environ.get('PGHOST', 'localhost')} port={os.environ.get('PGPORT', '5432')} "
                    f"dbname={dbname} user={os.environ.get('PGUSER', 'postgres')}"
                    + (f" password={os.environ['PGPASSWORD']}" if os.environ.get("PGPASSWORD") else ""))
        import psycopg  # noqa: F401

    def rows(self, sql: str):
        import psycopg
        with psycopg.connect(self.dsn) as conn, conn.cursor(name="v") as cur:
            cur.itersize = 50000
            cur.execute(sql)
            for r in cur:
                yield tuple(None if v is None else (v if isinstance(v, (bytes, memoryview)) else str(v)) for v in r)

    def scalar(self, sql):
        import psycopg
        with psycopg.connect(self.dsn) as conn:
            return conn.execute(sql).fetchone()[0]


class Oracle:
    dialect = "oracle"

    def __init__(self):
        import oracledb
        oracledb.defaults.fetch_lobs = False
        self.conn = oracledb.connect(user=os.environ.get("ORA_USER", "kipia"),
                                     password=os.environ.get("ORA_PASSWORD", "Kipia_2026"),
                                     dsn=os.environ.get("ORA_DSN", "localhost:1521/FREEPDB1"))
        with self.conn.cursor() as c:
            c.execute("ALTER SESSION SET TIME_ZONE = '+00:00'")

    def rows(self, sql):
        cur = self.conn.cursor()
        try:
            cur.arraysize = 20000
            cur.prefetchrows = 20001
            cur.execute(sql)
            while True:
                batch = cur.fetchmany()
                if not batch:
                    break
                yield from batch
        finally:
            try:
                cur.close()
            except Exception:
                pass

    def scalar(self, sql):
        with self.conn.cursor() as cur:
            cur.execute(sql)
            return cur.fetchone()[0]

    def select(self, t: T) -> str:
        return f"SELECT {', '.join(ora_expr(c) for c in t.cols)} FROM {t.ora_name}"

    def count(self, t: T) -> str:
        return f"SELECT COUNT(*) FROM {t.ora_name}"


class MySQL:
    dialect = "mysql"

    def _connect(self):
        import mysql.connector
        return mysql.connector.connect(host=os.environ.get("MYSQL_HOST", "localhost"),
                                       port=int(os.environ.get("MYSQL_PORT", "3306")),
                                       user=os.environ.get("MYSQL_USER", "kipia"),
                                       password=os.environ.get("MYSQL_PASSWORD", "Kipia_2026"),
                                       database="kipia", charset="utf8mb4", collation="utf8mb4_0900_as_ci",
                                       time_zone="+00:00", use_pure=False)

    def rows(self, sql):
        conn = self._connect()        # своё соединение на запрос: результат читается потоком
        try:
            cur = conn.cursor()
            cur.execute(sql)
            while True:
                batch = cur.fetchmany(20000)
                if not batch:
                    break
                yield from batch
            cur.close()
        finally:
            conn.close()

    def scalar(self, sql):
        conn = self._connect()
        try:
            cur = conn.cursor()
            cur.execute(sql)
            return cur.fetchall()[0][0]
        finally:
            conn.close()

    def select(self, t: T) -> str:
        return f"SELECT {', '.join(my_expr(c) for c in t.cols)} FROM `{t.my_name}`"

    def count(self, t: T) -> str:
        return f"SELECT COUNT(*) FROM `{t.my_name}`"


class MSSQL:
    dialect = "mssql"

    def _connect(self):
        import pymssql
        return pymssql.connect(server=os.environ.get("MSSQL_HOST", "localhost"),
                               port=os.environ.get("MSSQL_PORT", "1433"),
                               user=os.environ.get("MSSQL_USER", "sa"),
                               password=os.environ.get("MSSQL_PASSWORD", "Kipia_2026!"),
                               database="Kipia", charset="UTF-8")

    def rows(self, sql):
        # pymssql: у соединения один активный результат — отдельное соединение
        # на каждый запрос, строки читаются потоком
        conn = self._connect()
        try:
            cur = conn.cursor()
            cur.execute(sql)
            while True:
                batch = cur.fetchmany(20000)
                if not batch:
                    break
                yield from batch
        finally:
            conn.close()

    def scalar(self, sql):
        conn = self._connect()
        try:
            cur = conn.cursor()
            cur.execute(sql)
            return cur.fetchall()[0][0]
        finally:
            conn.close()

    def select(self, t: T) -> str:
        return f"SELECT {', '.join(ms_expr(c) for c in t.cols)} FROM {t.ms_name}"

    def count(self, t: T) -> str:
        return f"SELECT COUNT(*) FROM {t.ms_name}"


def open_source(name: str):
    return {"oracle": Oracle, "mysql": MySQL, "mssql": MSSQL}[name]()


def target_rows(t: T, pg: PG):
    yield from pg.rows(f"SELECT {', '.join(pg_expr(c) for c in t.cols)} FROM {t.pg_name}")


def digest(rows, t: T) -> Acc:
    acc = Acc()
    kinds = [c.kind for c in t.cols]
    for r in rows:
        acc.add([norm(v, k) for v, k in zip(r, kinds)])
    return acc


# ===========================================================================
# Ключи (сохранение нормализации) — из каталогов СУБД
# ===========================================================================
def _pred(p: str) -> str:
    """Нормализация условия частичного/функционального ключа:
    "(assignment_role)::text = 'LEAD'::text" и "[AssignmentRole]='LEAD'" -> "assignment_role = 'lead'"."""
    p = re.sub(r"::[\w ]+(\([\d, ]+\))?", "", p or "")
    p = re.sub(r"_utf8mb4\b|N'", "'", p)
    p = p.replace("''", "'")
    p = re.sub(r"[\[\]`\"()]", "", p)
    p = re.sub(r"\b([A-Z][a-z]+(?:[A-Z][a-z]*)+)\b", lambda m: snake(m.group(1)), p)   # CamelCase -> snake
    return re.sub(r"\s*=\s*", " = ", re.sub(r"\s+", " ", p)).strip().lower()


def _expr_key(expr: str):
    """Функциональный уникальный индекс -> (столбцы, условие).
    UPPER(email) -> (email); CASE WHEN role='LEAD' THEN order_id END -> (order_id) WHERE role = 'lead'."""
    e = re.sub(r"[`\"\[\]]", "", expr.replace("\\'", "'"))
    m = re.search(r"case\s+(\w+)\s+when\s+('[^']*')\s+then\s+\(?(\w+)\)?\s+end", e, re.I | re.S)
    if m:                                         # Oracle: CASE "ROLE" WHEN 'LEAD' THEN "ORDER_ID" END
        return (m.group(3).lower(),), _pred(f"{m.group(1)} = {m.group(2)}")
    m = re.search(r"case\s+when\s*\(?\s*(.+?)\s*\)?\s+then\s+\(?(\w+)\)?\s+end", e, re.I | re.S)
    if m:
        return (m.group(2).lower(),), _pred(m.group(1))
    m = re.fullmatch(r"\s*\(?\s*(?:upper|lower)\s*\(\s*(\w+)\s*\)\s*\)?\s*", e, re.I)
    if m:
        return (m.group(1).lower(),), ""
    return (e.strip().lower(),), ""


def keys_from_pg(pg: PG) -> dict[str, set]:
    sql = """
        SELECT c.relname,
               CASE WHEN i.indisprimary THEN 'PK' ELSE 'UQ' END,
               (SELECT string_agg(a.attname, ',' ORDER BY a.attname)
                  FROM unnest(i.indkey) k JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = k),
               coalesce(pg_get_expr(i.indpred, i.indrelid), '')
          FROM pg_index i
          JOIN pg_class c ON c.oid = i.indrelid
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'kipia' AND c.relkind IN ('r', 'p')
           AND i.indisunique AND NOT c.relispartition"""
    out: dict[str, set] = {}
    for rel, kind, cols, pred in pg.rows(sql):
        out.setdefault(rel, set()).add((kind, tuple(sorted(cols.split(","))), _pred(pred)))
    return out


def keys_from_oracle(db: Oracle) -> dict[str, set]:
    sql = """
        SELECT i.table_name, i.index_name,
               CASE WHEN c.constraint_type = 'P' THEN 'PK' ELSE 'UQ' END,
               ic.column_name, ie.column_expression
          FROM user_indexes i
          JOIN user_ind_columns ic ON ic.index_name = i.index_name
          LEFT JOIN user_constraints c ON c.index_name = i.index_name AND c.constraint_type = 'P'
          LEFT JOIN user_ind_expressions ie ON ie.index_name = ic.index_name AND ie.column_position = ic.column_position
         WHERE i.uniqueness = 'UNIQUE' AND i.table_name NOT LIKE 'BIN$%' AND i.table_name NOT LIKE 'STG\\_%' ESCAPE '\\'
           AND i.index_type <> 'LOB'
         ORDER BY i.table_name, i.index_name, ic.column_position"""
    return _group_keys((tn.lower(), ix, kind, col, expr) for tn, ix, kind, col, expr in db.rows(sql))


def keys_from_mysql(db: MySQL) -> dict[str, set]:
    sql = """
        SELECT table_name, index_name, IF(index_name = 'PRIMARY', 'PK', 'UQ'), column_name, expression
          FROM information_schema.statistics
         WHERE table_schema = 'kipia' AND non_unique = 0
         ORDER BY table_name, index_name, seq_in_index"""
    return _group_keys((tn, ix, kind, col, expr) for tn, ix, kind, col, expr in db.rows(sql))


def keys_from_mssql(db: MSSQL) -> dict[str, set]:
    sql = """
        SELECT t.name, i.name, CASE WHEN i.is_primary_key = 1 THEN 'PK' ELSE 'UQ' END,
               c.name, i.filter_definition
          FROM sys.indexes i
          JOIN sys.tables t ON t.object_id = i.object_id
          JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0
          JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
         WHERE i.is_unique = 1 AND t.is_ms_shipped = 0
         ORDER BY t.name, i.name, ic.key_ordinal"""
    out: dict[str, set] = {}
    groups: dict = {}
    for tn, ix, kind, col, filt in db.rows(sql):
        g = groups.setdefault((snake(tn), ix), [kind, [], filt])
        g[1].append(snake(col))
    for (tn, _), (kind, cols, filt) in groups.items():
        pred = ""
        if filt:
            m = re.fullmatch(r"\(\[(\w+)\] IS NOT NULL\)", filt.strip())
            # «WHERE col IS NOT NULL» по самому ключу — это полный ключ (NULL в ключ не входят)
            pred = "" if m and (snake(m.group(1)),) == tuple(sorted(cols)) else _pred(filt)
        out.setdefault(tn, set()).add((kind, tuple(sorted(cols)), pred))
    return out


def _group_keys(rows) -> dict[str, set]:
    groups: dict = {}
    for tn, ix, kind, col, expr in rows:
        g = groups.setdefault((tn, ix), [kind, [], ""])
        if expr:                                     # функциональный индекс
            cols, pred = _expr_key(str(expr))
            g[1].extend(cols)
            g[2] = pred
        else:
            g[1].append(col.lower())
    out: dict[str, set] = {}
    for (tn, _), (kind, cols, pred) in groups.items():
        out.setdefault(tn, set()).add((kind, tuple(sorted(cols)), pred))
    return out


def fmt_keys(ks: set) -> str:
    parts = []
    for kind, cols, pred in sorted(ks):
        s = f"{kind}({', '.join(cols)})"
        if pred:
            s += f" WHERE {pred}"
        parts.append(s)
    return "; ".join(parts)


# ===========================================================================
# Команды
# ===========================================================================
def cmd_counts(args, pg, src, report):
    ok = True
    report.append("## Число строк\n\n| таблица | источник | цель | совпадает |\n|---|---:|---:|:---:|")
    if VERBOSE:
        print(f"{'таблица':34s} {'источник':>11s} {'цель':>11s}")
    t0, good, total = time.perf_counter(), 0, 0
    for t in TABLES:
        a = int(src.scalar(src.count(t)))
        b = int(pg.scalar(f"SELECT count(*) FROM {t.pg_name}"))
        same = a == b
        ok &= same
        good += same
        total += b
        if VERBOSE or not same:
            print(f"  {'' if same else RED + '✖ '}{t.pg_name:34s} {a:>11d} {b:>11d}  "
                  f"{'OK' if same else 'РАСХОЖДЕНИЕ'}{RESET}")
        report.append(f"| {t.pg_name} | {a} | {b} | {'✓' if same else '✗'} |")
    report.append("")
    STATS.append(["число строк (COUNT)", f"{good} / {len(TABLES)}", pretty.num(total),
                  f"{time.perf_counter() - t0:.1f}"])
    return ok


def cmd_checksums(args, pg, src, report):
    ok = True
    report.append("## Контрольные суммы содержимого\n\n| таблица | строк | md5-сумма источника | md5-сумма цели | совпадает |\n"
                  "|---|---:|---|---|:---:|")
    t0, good, total = time.perf_counter(), 0, 0
    for t in TABLES:
        t1 = time.perf_counter()
        a = digest(src.rows(src.select(t)), t)
        b = digest(target_rows(t, pg), t)
        same = a.n == b.n and a.s == b.s
        ok &= same
        good += same
        total += a.n
        if VERBOSE or not same:
            print(f"  {'' if same else RED + '✖ '}{t.pg_name:34s} {a.n:>9d}  {a.hex[:12]}  {b.hex[:12]}  "
                  f"{'OK' if same else 'РАСХОЖДЕНИЕ'}{RESET}")
        elif a.n >= 100_000:
            print(f"  {DIM}· {t.name}: сверено {pretty.num(a.n)} строк × 2 стороны за "
                  f"{time.perf_counter() - t1:.0f} с{RESET}", flush=True)
        report.append(f"| {t.pg_name} | {a.n} | `{a.hex[:16]}` | `{b.hex[:16]}` | {'✓' if same else '✗'} |")
        if not same and a.n <= 200_000:
            for line in diff_sample(t, src, pg):
                print("      " + line)
                report.append(f"|  | {line} | | | |")
    report.append("")
    STATS.append(["контрольные суммы (md5 строк)", f"{good} / {len(TABLES)}", pretty.num(total),
                  f"{time.perf_counter() - t0:.1f}"])
    return ok


def _norm_rows(rows, t: T) -> dict:
    kinds = [c.kind for c in t.cols]
    idx = [i for i, c in enumerate(t.cols) if c.name in t.pk]
    out = {}
    for r in rows:
        v = [norm(x, k) for x, k in zip(r, kinds)]
        out[tuple(v[i] for i in idx)] = v
    return out


def diff_sample(t: T, src, pg, limit: int = 3) -> list[str]:
    """Первые различающиеся строки: какие столбцы и какие значения расходятся."""
    a = _norm_rows(src.rows(src.select(t)), t)
    b = _norm_rows(target_rows(t, pg), t)
    lines = []
    for key in sorted(set(a) | set(b), key=str):
        ra, rb = a.get(key), b.get(key)
        if ra == rb:
            continue
        if ra is None or rb is None:
            lines.append(f"ключ {key}: {'нет в источнике' if ra is None else 'нет в цели'}")
        else:
            cols = [f"{c.name}: {x!r} -> {y!r}" for c, x, y in zip(t.cols, ra, rb) if x != y]
            lines.append(f"ключ {key}: " + "; ".join(cols))
        if len(lines) >= limit:
            break
    return lines


def cmd_keys(args, pg, src, report):
    t0, good, nkeys = time.perf_counter(), 0, 0
    srck = {"oracle": keys_from_oracle, "mysql": keys_from_mysql, "mssql": keys_from_mssql}[src.dialect](src)
    dst = keys_from_pg(pg)
    ok = True
    report.append("## Потенциальные ключи (нормализация)\n\n"
                  "Ключи — детерминанты всех функциональных зависимостей. Совпадение множеств ключей "
                  "каждой таблицы (по каталогам обеих СУБД) означает, что отношения находятся в тех же "
                  "нормальных формах.\n\n| таблица | ключи в источнике | ключи в цели | совпадает |\n|---|---|---|:---:|")
    for t in TABLES:
        n = t.name
        a, b = srck.get(n, set()), dst.get(n, set())
        same = a == b
        ok &= same
        good += same
        nkeys += len(b)
        if VERBOSE or not same:
            print(f"  {'' if same else RED + '✖ '}{n:24s} {'OK' if same else 'РАСХОЖДЕНИЕ'}  {fmt_keys(a)}{RESET}")
        if not same:
            print(f"  {'':24s} цель: {fmt_keys(b)}")
        report.append(f"| {n} | {fmt_keys(a)} | {fmt_keys(b)} | {'✓' if same else '✗'} |")
    report.append("")
    STATS.append(["ключи PK/UNIQUE (каталоги СУБД)", f"{good} / {len(TABLES)}", f"ключей: {nkeys}",
                  f"{time.perf_counter() - t0:.1f}"])
    return ok


def cmd_cross(args, report):
    """Три целевые базы между собой: те же нормализованные выражения, свёртка на сервере."""
    pgs = {s: PG(TARGET_DB[s]) for s in SOURCES}
    ok = True
    report.append("## Три миграции — одинаковый результат\n\n| таблица | строк | kipia_oracle | kipia_mysql | kipia_mssql | совпадает |\n"
                  "|---|---:|---|---|---|:---:|")
    if VERBOSE:
        print(f"{'таблица':26s} {'строк':>10s}  " + "  ".join(f"{TARGET_DB[s]:>16s}" for s in SOURCES))
    t0, good, total = time.perf_counter(), 0, 0
    for t in TABLES:
        def cx(c):
            e = f"({pg_expr(c)})::text"
            if c.kind == "xml":      # Oracle XMLTYPE может вернуть документ с отступами — смысл тот же
                e = f"regexp_replace(regexp_replace({e}, '>[[:space:]]+<', '><', 'g'), '^[[:space:]]+|[[:space:]]+$', '', 'g')"
            return f"coalesce({e}, '<null>')"
        expr = " || '|' || ".join(cx(c) for c in t.cols)
        sql = (f"SELECT count(*), coalesce(sum(('x' || substr(md5({expr}), 1, 15))::bit(60)::bigint), 0) "
               f"FROM {t.pg_name}")
        res = {}
        for s, pg in pgs.items():
            try:
                n, h = next(pg.rows(sql))
                res[s] = (int(n), f"{int(h):x}")
            except Exception as e:                    # база ещё не создана / не загружена
                res[s] = (-1, type(e).__name__)
        same = len({v for v in res.values()}) == 1
        ok &= same
        good += same
        total += max(res["oracle"][0], 0)
        if VERBOSE or not same:
            print(f"  {'' if same else RED + '✖ '}{t.name:26s} {res['oracle'][0]:>10d}  "
                  + "  ".join(f"{res[s][1][:16]:>16s}" for s in SOURCES)
                  + f"  {'OK' if same else 'РАСХОЖДЕНИЕ'}{RESET}")
        report.append(f"| {t.name} | {res['oracle'][0]} | " + " | ".join(f"`{res[s][1][:12]}`" for s in SOURCES)
                      + f" | {'✓' if same else '✗'} |")
    report.append("")
    STATS.append(["kipia_oracle = kipia_mysql = kipia_mssql", f"{good} / {len(TABLES)}", pretty.num(total),
                  f"{time.perf_counter() - t0:.1f}"])
    return ok


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["counts", "checksums", "keys", "all", "cross"])
    ap.add_argument("--source", choices=list(SOURCES))
    ap.add_argument("--report", help="записать отчёт в Markdown")
    args = ap.parse_args()

    results = {}
    if args.command == "cross":
        report = [f"# Сравнение трёх целевых баз\n\nвремя: {datetime.now().strftime('%Y-%m-%d %H:%M')}\n"]
        results["cross"] = cmd_cross(args, report)
        title = "Три целевые базы между собой (свёртка md5 на сервере)"
    else:
        if not args.source:
            ap.error("нужен --source")
        pg = PG(TARGET_DB[args.source])
        src = open_source(args.source)
        report = [f"# Валидация миграции {SOURCES[args.source]} -> PostgreSQL\n\n"
                  f"Источник: {SOURCES[args.source]}; цель: {TARGET_DB[args.source]} "
                  f"(PostgreSQL {pg.scalar('SHOW server_version')}); "
                  f"время: {datetime.now().strftime('%Y-%m-%d %H:%M')}\n"]
        for name, fn in [("counts", cmd_counts), ("checksums", cmd_checksums), ("keys", cmd_keys)]:
            if args.command in (name, "all"):
                results[name] = fn(args, pg, src, report)
        title = f"Сверка {SOURCES[args.source]} → {TARGET_DB[args.source]}"
    summary = ", ".join(f"{k}: {'OK' if v else 'РАСХОЖДЕНИЯ'}" for k, v in results.items())
    print(pretty.box(title, ["проверка", "совпало таблиц", "объём", "сек"], STATS, align="lrrr"))
    if all(results.values()):
        print(f"  {GREEN}{BOLD}✔ ИТОГ: всё совпало{RESET}")
    else:
        print(f"  {RED}{BOLD}✖ ИТОГ: {summary}{RESET}")
    report.insert(1, f"**Итог:** {summary}\n")
    if args.report:
        Path(args.report).parent.mkdir(parents=True, exist_ok=True)
        Path(args.report).write_text("\n".join(report) + "\n", encoding="utf-8")
        print(f"  {DIM}подробный отчёт: {args.report}{RESET}")
    sys.exit(0 if all(results.values()) else 1)


if __name__ == "__main__":
    main()
