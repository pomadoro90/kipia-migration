#!/usr/bin/env python3
"""
Замеры скорости переноса.

  python3 bench.py tools-tables   разобрать журналы ora2pg и pgloader: время по таблицам
                                  -> дописать в logs/bench_tables.csv
  python3 bench.py report         сводка logs/bench.csv и logs/bench_tables.csv
                                  -> report/bench.md (и вывод в терминал)

logs/bench.csv пишет migrate_all.sh (функция bench): источник, способ
(sqlldr / load_data / bulk_insert / ora2pg / pgloader / uniload / postgres),
фаза (source_load / transfer / post_load / schema_export), секунды, строк в цели.
"""
from __future__ import annotations

import csv
import re
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "generator"))
from spec import TABLES  # noqa: E402
sys.path.insert(0, str(ROOT / "migration" / "common"))
import pretty  # noqa: E402

MS_TO_MODEL = {t.ms.lower(): t.name for t in TABLES}       # mainttask -> maint_task
LOGS = ROOT / "logs"
SRC_NAMES = {"oracle": "Oracle", "mysql": "MySQL", "mssql": "MS SQL"}
PHASES = {"source_load": "загрузка в источник", "transfer": "перенос в PostgreSQL",
          "post_load": "пост-обработка в PG", "schema_export": "экспорт схемы ora2pg"}


def _append_tables(rows: list[tuple]):
    p = LOGS / "bench_tables.csv"
    new = not p.exists()
    LOGS.mkdir(exist_ok=True)
    with p.open("a", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh)
        if new:
            w.writerow(["ts", "source", "method", "table", "rows", "seconds"])
        stamp = time.strftime("%Y-%m-%d %H:%M:%S")
        for r in rows:
            w.writerow([stamp, *r])


def tools_tables(sources=("oracle", "mysql", "mssql")):
    out = []
    copy_log = ROOT / "migration" / "oracle" / "out" / "copy.log"
    if "oracle" in sources and copy_log.exists():
        # [====>] 917280/917280 rows (100.0%) Table MEASUREMENT (11 sec., 83389 recs/sec)
        for m in re.finditer(r"(\d+)/\d+ rows \([\d.]+%\) Table (\w+) \((\d+) sec",
                             copy_log.read_text(encoding="utf-8", errors="replace")):
            out.append(("oracle", "ora2pg", m.group(2).lower(), int(m.group(1)), float(m.group(3))))
    for src in [x for x in ("mysql", "mssql") if x in sources]:
        p = ROOT / "migration" / src / "out" / "pgloader.summary.txt"
        if not p.exists():
            continue
        for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
            m = re.match(rf"\s*stg_{src}\.\"?(\w+)\"?\s+(\d+)\s+(\d+)\s+.*?([\d.]+)s\s*$", line)
            if m:
                name = MS_TO_MODEL.get(m.group(1), m.group(1))
                out.append((src, "pgloader", name, int(m.group(3)), float(m.group(4))))
    _append_tables(out)
    print(f"по таблицам: {len(out)} записей -> logs/bench_tables.csv")


def _latest(rows, key):
    d = {}
    for r in rows:
        d[key(r)] = r            # файл дописывается по времени — последняя запись побеждает
    return d


def report():
    bench_p = LOGS / "bench.csv"
    if not bench_p.exists():
        sys.exit("нет logs/bench.csv — сначала выполните этапы migrate_all.sh")
    rows = list(csv.DictReader(bench_p.open(encoding="utf-8")))
    last = _latest(rows, lambda r: (r["source"], r["method"], r["phase"]))
    md = ["# Скорость переноса данных в PostgreSQL\n",
          f"Сформировано: {time.strftime('%Y-%m-%d %H:%M')}\n",
          "## Итоги по этапам\n",
          "| источник | способ | этап | время, с | строк | строк/с | итог |", "|---|---|---|---:|---:|---:|:---:|"]
    for (src, method, phase), r in sorted(last.items(), key=lambda kv: (kv[0][0], kv[0][2], kv[0][1])):
        sec = float(r["seconds"])
        n = int(r["rows"]) if r.get("rows") else 0
        speed = f"{n / sec:,.0f}".replace(",", " ") if n and sec else ""
        n_txt = f"{n:,}".replace(",", " ") if n else ""
        md.append(f"| {SRC_NAMES.get(src, src)} | {method} | {PHASES.get(phase, phase)} | {sec:.1f} | "
                  f"{n_txt} | {speed} | {r['status']} |")

    md += ["\n## Перенос: штатная утилита и единый загрузчик\n",
           "| источник | утилита, с | единый загрузчик, с | строк/с (утилита) | строк/с (единый) |",
           "|---|---:|---:|---:|---:|"]
    for src in SRC_NAMES:
        tool = next((r for (s, m, p), r in last.items() if s == src and p == "transfer" and m != "uniload"), None)
        uni = last.get((src, "uniload", "transfer"))

        def cell(r, what):
            if not r:
                return "—"
            sec, n = float(r["seconds"]), int(r["rows"] or 0)
            return f"{sec:.1f}" if what == "sec" else (f"{n / sec:,.0f}".replace(",", " ") if n and sec else "—")
        md.append(f"| {SRC_NAMES[src]} | {cell(tool, 'sec')} | {cell(uni, 'sec')} | "
                  f"{cell(tool, 'speed')} | {cell(uni, 'speed')} |")

    tp = LOGS / "bench_tables.csv"
    tl = {}
    if tp.exists():
        trows = list(csv.DictReader(tp.open(encoding="utf-8")))
        tl = _latest(trows, lambda r: (r["source"], r["method"], r["table"]))
        md += ["\n## По таблицам: самая большая таблица и все остальные\n",
               "| источник | способ | таблица | строк | время, с | строк/с |", "|---|---|---|---:|---:|---:|"]
        groups: dict = {}
        for r in tl.values():
            r = dict(r, table=MS_TO_MODEL.get(r["table"], r["table"]))
            groups.setdefault((r["source"], r["method"]), []).append(r)
        for (src, method), rs in sorted(groups.items()):
            big = [r for r in rs if int(r["rows"]) >= 100_000]
            rest = [r for r in rs if int(r["rows"]) < 100_000]
            items = [(r["table"], int(r["rows"]), float(r["seconds"])) for r in big]
            if rest:
                # время мелких таблиц у утилит частично параллельно — сумма даёт верхнюю оценку
                items.append((f"остальные {len(rest)} таблиц", sum(int(r["rows"]) for r in rest),
                              sum(float(r["seconds"]) for r in rest)))
            for name, n, sec in items:
                speed = f"{n / sec:,.0f}".replace(",", " ") if sec else "—"
                md.append(f"| {SRC_NAMES.get(src, src)} | {method} | {name} | {n:,} | {sec:.2f} | {speed} |"
                          .replace(",", " ", 1) if False else
                          f"| {SRC_NAMES.get(src, src)} | {method} | {name} | " + f"{n:,}".replace(",", " ")
                          + f" | {sec:.2f} | {speed} |")
    out = ROOT / "report" / "bench.md"
    out.parent.mkdir(exist_ok=True)
    out.write_text("\n".join(md) + "\n", encoding="utf-8")
    terminal(last, tl if tp.exists() else {})
    print(f"\nСводка: {out.relative_to(ROOT)}")


def _total_rows() -> int:
    try:
        import json
        c = json.loads((ROOT / "data" / "counts.json").read_text(encoding="utf-8"))["counts"]
        return sum(c.values())
    except Exception:
        return 0


def terminal(last: dict, tl: dict):
    """Итоговые таблицы для терминала (и слайда)."""
    def get(src, method, phase):
        return last.get((src, method, phase))

    def sp(n, sec):
        return pretty.num(int(n / sec)) if n and sec else "—"

    total = _total_rows()
    loaders = {"oracle": "sqlldr", "mysql": "load_data", "mssql": "bulk_insert"}
    lname = {"sqlldr": "SQL*Loader", "load_data": "LOAD DATA", "bulk_insert": "BULK INSERT"}
    rows = []
    for src, m in loaders.items():
        r = get(src, m, "source_load")
        if r:
            sec = float(r["seconds"])
            rows.append([SRC_NAMES[src], lname[m], f"{sec:.1f}", sp(total, sec), r["status"]])
    if rows:
        print(pretty.box(f"Загрузка синтетических данных в источники ({pretty.num(total)} строк)",
                         ["СУБД", "способ", "сек", "строк/с", "итог"], rows, align="llrrl"))
        print()

    rows = []
    for src in SRC_NAMES:
        tool = next((r for (s, m, p), r in last.items() if s == src and p == "transfer" and m != "uniload"), None)
        uni = get(src, "uniload", "transfer")
        post = get(src, "postgres", "post_load")
        if not (tool or uni):
            continue

        def cells(r):
            if not r:
                return ["—", "—"]
            sec, n = float(r["seconds"]), int(r["rows"] or 0)
            mark = "" if r["status"] == "ok" else " ✖"
            return [f"{sec:.1f}{mark}", sp(n, sec)]
        tname = tool["method"] if tool else ""
        rows.append([SRC_NAMES[src], tname, *cells(tool), *cells(uni),
                     f"{float(post['seconds']):.1f}" if post else "—"])
    if rows:
        print(pretty.box("Перенос в PostgreSQL: штатная утилита и единый загрузчик",
                         ["источник", "утилита", "сек", "строк/с", "единый, сек", "строк/с", "пост-обр., сек"],
                         rows, align="llrrrrr",
                         note="утилита: ora2pg — COPY напрямую в kipia; pgloader — в staging + INSERT…SELECT в kipia"))
        print()

    rows = []
    for (src, method, table), r in sorted(tl.items()):
        if MS_TO_MODEL.get(table, table) != "measurement":
            continue
        sec, n = float(r["seconds"]), int(r["rows"])
        rows.append([SRC_NAMES.get(src, src), method, pretty.num(n), f"{sec:.1f}", sp(n, sec)])
    if rows:
        print(pretty.box("Самая большая таблица: measurement (4 столбца, узкие строки)",
                         ["источник", "способ", "строк", "сек", "строк/с"], rows, align="llrrr",
                         note="у утилит — время копирования одной таблицы по их журналам; у pgloader без шага staging → kipia"))


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "report"
    if cmd == "tools-tables":
        tools_tables(tuple(sys.argv[2:]) or ("oracle", "mysql", "mssql"))
    else:
        report()
