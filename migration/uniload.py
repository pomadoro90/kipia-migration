#!/usr/bin/env python3
"""
Единый загрузчик: одна и та же программа переносит данные из любой из трёх
исходных СУБД в PostgreSQL. В отличие от штатных утилит (ora2pg, pgloader),
у всех трёх источников здесь одинаковый путь:

    SELECT из источника (драйвер СУБД, пачками)  ->  очередь  ->  COPY FROM STDIN

Чтение и запись идут в двух потоках параллельно. Поэтому разница во времени
между источниками — это в основном скорость выдачи данных самой СУБД и её
драйвером, а не особенности утилиты. Результат — в выверенной схеме kipia
базы kipia_<источник>.

  python3 uniload.py --source oracle|mysql|mssql [--bench logs/bench_tables.csv]

Перед загрузкой таблицы очищаются, триггеры (в т. ч. FK-триггеры) выключаются;
после — включаются. FK проверяет migr.check_foreign_keys() на этапе link.
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import queue
import sys
import threading
import time
from datetime import timedelta, timezone
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "generator"))
from spec import DATA_TABLES, TARGET_DB, T, C  # noqa: E402
sys.path.insert(0, str(ROOT / "migration" / "common"))
import pretty  # noqa: E402

UTC = timezone.utc
BATCH = 20_000
PROGRESS = 2_000_000                       # строка «… measurement: N строк» в терминале
VERBOSE = os.environ.get("VERBOSE") == "1"


# ---------------------------------------------------------------------------
# Выражения SELECT по диалектам и доводка значений в Python
# ---------------------------------------------------------------------------
def ora_expr(c: C) -> str:
    n = c.name.upper()
    if c.kind == "tstz":                 # драйвер теряет зону -> берём момент в UTC
        return f"SYS_EXTRACT_UTC({n})"
    if c.kind == "xml":
        return f"CASE WHEN {n} IS NULL THEN NULL ELSE XMLSERIALIZE(CONTENT {n} AS CLOB) END"
    return n


def my_expr(c: C) -> str:
    return f"`{c.name}`"


def ms_expr(c: C) -> str:
    n = f"[{c.ms}]"
    if c.kind == "tstz":
        return f"CONVERT(varchar(33), {n}, 127)"          # ISO 8601 со смещением
    if c.kind == "hier":
        return f"{n}.ToString()"
    if c.kind == "uuid":
        return f"CONVERT(varchar(36), {n})"
    if c.kind == "xml":
        return f"CONVERT(nvarchar(max), {n})"
    return n


def _json_default(o):
    if isinstance(o, Decimal):
        return int(o) if o == o.to_integral_value() else float(o)
    if hasattr(o, "isoformat"):
        return o.isoformat()
    return str(o)


def _json_text(v):
    if v is None:
        return None
    if isinstance(v, (bytes, bytearray)):
        return v.decode("utf-8")
    if hasattr(v, "read"):                      # LOB-объект
        v = v.read()
    if isinstance(v, str):
        return v
    return json.dumps(v, ensure_ascii=False, default=_json_default)


def converter(c: C, source: str):
    """Функция доводки значения из драйвера до вида, который примет COPY."""
    k = c.kind
    if k in ("ts_utc", "tstz") and not (source == "mssql" and k == "tstz"):
        return lambda v: None if v is None else v.replace(tzinfo=UTC)
    if k == "bool":
        return lambda v: None if v is None else bool(v)
    if k == "interval" and source == "mssql":
        return lambda v: None if v is None else timedelta(minutes=int(v))
    if k == "hier":
        return lambda v: None if v is None else v.strip("/").replace("/", ".")
    if k == "uuid":
        return lambda v: None if v is None else str(v).lower()
    if k == "json":
        # Oracle 23ai отдаёт CLOB ... IS JSON уже разобранным (dict/list, числа — Decimal):
        # сериализуем обратно в JSON, иначе str() дал бы {'ключ': ...} — это не JSON
        return _json_text
    if k in ("xml", "clob"):
        return lambda v: None if v is None else (v.decode("utf-8") if isinstance(v, (bytes, bytearray)) else
                                                 (v.read() if hasattr(v, "read") else str(v)))
    if k == "blobhex":
        return lambda v: None if v is None else (v.read() if hasattr(v, "read") else bytes(v))
    if k == "d" and source == "oracle":          # Oracle DATE приходит как datetime
        return lambda v: None if v is None else v.date()
    return None


# ---------------------------------------------------------------------------
# Источники
# ---------------------------------------------------------------------------
def open_source(source: str):
    if source == "oracle":
        import oracledb
        oracledb.defaults.fetch_lobs = False        # CLOB/BLOB сразу строками и байтами
        conn = oracledb.connect(user=os.environ.get("ORA_USER", "kipia"),
                                password=os.environ.get("ORA_PASSWORD", "Kipia_2026"),
                                dsn=os.environ.get("ORA_DSN", "localhost:1521/FREEPDB1"))
        with conn.cursor() as c:
            c.execute("ALTER SESSION SET TIME_ZONE = '+00:00'")
        return conn
    if source == "mysql":
        import mysql.connector
        return mysql.connector.connect(host=os.environ.get("MYSQL_HOST", "localhost"),
                                       port=int(os.environ.get("MYSQL_PORT", "3306")),
                                       user=os.environ.get("MYSQL_USER", "kipia"),
                                       password=os.environ.get("MYSQL_PASSWORD", "Kipia_2026"),
                                       database="kipia", charset="utf8mb4", collation="utf8mb4_0900_as_ci",
                                       time_zone="+00:00", use_pure=False)
    if source == "mssql":
        import pymssql
        return pymssql.connect(server=os.environ.get("MSSQL_HOST", "localhost"),
                               port=os.environ.get("MSSQL_PORT", "1433"),
                               user=os.environ.get("MSSQL_USER", "sa"),
                               password=os.environ.get("MSSQL_PASSWORD", "Kipia_2026!"),
                               database="Kipia", charset="UTF-8")
    raise ValueError(source)


def select_sql(t: T, source: str) -> str:
    if source == "oracle":
        return f"SELECT {', '.join(ora_expr(c) for c in t.cols)} FROM {t.ora_name}"
    if source == "mysql":
        return f"SELECT {', '.join(my_expr(c) for c in t.cols)} FROM `{t.my_name}`"
    return f"SELECT {', '.join(ms_expr(c) for c in t.cols)} FROM {t.ms_name}"


def reader(conn, source: str, t: T, q: queue.Queue):
    try:
        cur = conn.cursor()
        if source == "oracle":
            cur.arraysize = BATCH
            cur.prefetchrows = BATCH + 1
        cur.execute(select_sql(t, source))
        while True:
            rows = cur.fetchmany(BATCH)
            if not rows:
                break
            q.put(rows)
        cur.close()
        q.put(None)
    except BaseException as e:          # ошибку передаём писателю
        q.put(e)


# ---------------------------------------------------------------------------
def pg_dsn(source: str) -> str:
    return (f"host={os.environ.get('PGHOST', 'localhost')} port={os.environ.get('PGPORT', '5432')} "
            f"dbname={TARGET_DB[source]} user={os.environ.get('PGUSER', 'postgres')}"
            + (f" password={os.environ['PGPASSWORD']}" if os.environ.get("PGPASSWORD") else ""))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--source", required=True, choices=["oracle", "mysql", "mssql"])
    ap.add_argument("--bench", help="дописать время по таблицам в CSV")
    ap.add_argument("--tables", nargs="*", help="только эти таблицы (по умолчанию все)")
    ap.add_argument("--method", default="uniload", help="метка способа в файле замеров")
    args = ap.parse_args()

    import psycopg
    src = open_source(args.source)
    tables = [t for t in DATA_TABLES if not args.tables or t.name in args.tables]
    results = []
    t_all = time.perf_counter()
    with psycopg.connect(pg_dsn(args.source), autocommit=True) as pg:
        pg.execute("SET timezone = 'UTC'")
        pg.execute("CALL migr.set_triggers('kipia', false)")
        if args.tables:
            # дозагрузка отдельных таблиц (например, part_category, которую утилита
            # не переносит): только их и очищаем; FK-триггеры выключены — без каскада
            for t in tables:
                pg.execute(f"DELETE FROM {t.pg_name}")
        else:
            pg.execute("CALL migr.truncate_schema('kipia')")
        if VERBOSE:
            print(f"{'таблица':26s} {'строк':>11s} {'сек':>8s} {'строк/с':>10s}")
        for t in tables:
            convs = [converter(c, args.source) for c in t.cols]
            idx = [(i, f) for i, f in enumerate(convs) if f]
            q: queue.Queue = queue.Queue(maxsize=8)
            t0 = time.perf_counter()
            th = threading.Thread(target=reader, args=(src, args.source, t, q), daemon=True)
            th.start()
            n = 0
            cols = ", ".join(c.name for c in t.cols)
            with pg.cursor() as cur, cur.copy(f"COPY {t.pg_name} ({cols}) FROM STDIN") as cp:
                while True:
                    item = q.get()
                    if item is None:
                        break
                    if isinstance(item, BaseException):
                        raise item
                    if n // PROGRESS != (n + len(item)) // PROGRESS:
                        done = f"{(n + len(item)) // PROGRESS * PROGRESS:,d}".replace(",", " ")
                        print(f"    … {t.name}: {done} строк, {time.perf_counter() - t0:.0f} с", flush=True)
                    for r in item:
                        if idx:
                            r = list(r)
                            for i, f in idx:
                                r[i] = f(r[i])
                        cp.write_row(r)
                    n += len(item)
            th.join()
            sec = time.perf_counter() - t0
            results.append((t.name, n, sec))
            if VERBOSE:
                print(f"{t.name:26s} {n:>11,d} {sec:>8.2f} {n / sec if sec else 0:>10,.0f}".replace(",", " "))
        pg.execute("CALL migr.set_triggers('kipia', true)")
    total = time.perf_counter() - t_all
    n_all = sum(r[1] for r in results)
    names = {"oracle": "Oracle", "mysql": "MySQL", "mssql": "MS SQL"}
    print(pretty.table_summary(f"Единый загрузчик (SELECT → COPY): {names[args.source]} → {TARGET_DB[args.source]}",
                               results, top=3 if args.tables else 5, total_sec=total,
                               note="чтение из источника и COPY в PostgreSQL идут в двух потоках параллельно"))
    if args.bench:
        p = Path(args.bench)
        new = not p.exists()
        p.parent.mkdir(parents=True, exist_ok=True)
        with p.open("a", newline="", encoding="utf-8") as fh:
            w = csv.writer(fh)
            if new:
                w.writerow(["ts", "source", "method", "table", "rows", "seconds"])
            stamp = time.strftime("%Y-%m-%d %H:%M:%S")
            for name, n, sec in results:
                w.writerow([stamp, args.source, args.method, name, n, f"{sec:.3f}"])


if __name__ == "__main__":
    main()
