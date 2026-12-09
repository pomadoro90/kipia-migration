#!/usr/bin/env python3
"""
Компактные «презентационные» сводки по выводу утилит и наших скриптов.

  python3 pretty.py sqlldr   <raw.log>   [заголовок]   SQL*Loader (Oracle)
  python3 pretty.py mysql    <raw.log>   [заголовок]   LOAD DATA (MySQL)
  python3 pretty.py mssql    <raw.log>   [заголовок]   BULK INSERT (MS SQL)
  python3 pretty.py ora2pg   <copy.log>  [заголовок]   ora2pg -t COPY
  python3 pretty.py pgloader <summary>   [заголовок]   pgloader
  python3 pretty.py stage    <log>       [заголовок]   staging -> kipia (psql \\timing)

Полный вывод лежит в logs/raw/, здесь — только суть: крупные таблицы,
«остальные N таблиц», итог, время и скорость.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

BOLD, DIM, GREEN, RED, CYAN, RESET = "\033[1m", "\033[2m", "\033[32m", "\033[31m", "\033[36m", "\033[0m"


def num(n) -> str:
    if n is None or n == "":
        return ""
    if isinstance(n, float):
        return f"{n:,.1f}".replace(",", " ")
    return f"{int(n):,}".replace(",", " ")


def box(title: str, headers: list[str], rows: list[list], footer: list | None = None,
        align: str | None = None, note: str | None = None) -> str:
    """Таблица с рамкой из псевдографики. align: 'l'/'r' на столбец."""
    align = align or ("l" + "r" * (len(headers) - 1))
    cells = [[str(c) for c in r] for r in rows]
    foot = [str(c) for c in footer] if footer else None
    allrows = [headers] + cells + ([foot] if foot else [])
    w = [max(len(r[i]) for r in allrows) for i in range(len(headers))]

    def line(l, m, r):
        return "  " + l + m.join("─" * (x + 2) for x in w) + r

    def fmt(r, bold=False):
        parts = [(c.ljust(w[i]) if align[i] == "l" else c.rjust(w[i])) for i, c in enumerate(r)]
        s = "  │ " + " │ ".join(parts) + " │"
        return BOLD + s + RESET if bold else s

    out = [f"  {BOLD}{CYAN}{title}{RESET}"] if title else []
    out += [line("┌", "┬", "┐"), fmt(headers, True), line("├", "┼", "┤")]
    out += [fmt(r) for r in cells]
    if foot:
        out += [line("├", "┼", "┤"), fmt(foot, True)]
    out.append(line("└", "┴", "┘"))
    if note:
        out.append(f"  {DIM}{note}{RESET}")
    return "\n".join(out)


def table_summary(title: str, items: list[tuple], top: int = 5, with_time: bool = True,
                  total_sec: float | None = None, note: str | None = None) -> str:
    """items: (таблица, строк[, секунд]). Крупные таблицы + «остальные» + итог."""
    items = sorted(items, key=lambda x: -int(x[1]))
    head, rest = items[:top], items[top:]

    def speed(n, s):
        return num(int(n / s)) if s else "—"

    if with_time:
        hdr = ["таблица", "строк", "сек", "строк/с"]
        rows = [[t, num(n), f"{s:.2f}", speed(n, s)] for t, n, s, *_ in head]
        if rest:
            n = sum(int(r[1]) for r in rest)
            s = sum(float(r[2]) for r in rest)
            rows.append([f"прочие таблицы ({len(rest)})", num(n), f"{s:.2f}", speed(n, s)])
        n_all = sum(int(r[1]) for r in items)
        s_all = total_sec if total_sec is not None else sum(float(r[2]) for r in items)
        foot = [f"ИТОГО (таблиц: {len(items)})", num(n_all), f"{s_all:.2f}", speed(n_all, s_all)]
    else:
        hdr = ["таблица", "строк"]
        rows = [[t, num(n)] for t, n, *_ in head]
        if rest:
            rows.append([f"прочие таблицы ({len(rest)})", num(sum(int(r[1]) for r in rest))])
        foot = [f"ИТОГО (таблиц: {len(items)})", num(sum(int(r[1]) for r in items))]
    return box(title, hdr, rows, foot, note=note)


# ---------------------------------------------------------------- парсеры
def p_sqlldr(text: str):
    items, cur = [], None
    for line in text.splitlines():
        m = re.match(r"^== (\w+)( \(двоичные данные\))?$", line.strip())
        if m:
            cur = None if m.group(2) else m.group(1)
            continue
        m = re.match(r"^\s*(\d+) Rows? successfully loaded", line)
        if m and cur:
            items.append((cur, int(m.group(1))))
            cur = None
    return items


def p_mysql(text: str):
    items, cur, expect = [], None, False
    for line in text.splitlines():
        s = line.strip()
        m = re.match(r"^== (\w+)$", s)
        if m:
            cur = m.group(1)
            continue
        if s == "rows_loaded":
            expect = True
            continue
        if expect and cur and s.isdigit():
            items.append((cur, int(s)))
            cur, expect = None, False
    return items


def p_mssql(text: str):
    items, cur = [], None
    for line in text.splitlines():
        s = line.strip()
        m = re.match(r"^== (\w+)$", s)
        if m:
            cur = m.group(1)
            continue
        m = re.match(r"^rows: (\d+)$", s)
        if m and cur:
            items.append((cur, int(m.group(1))))
            cur = None
    return items


def p_ora2pg(text: str):
    last = {}
    for m in re.finditer(r"(\d+)/\d+ rows \([\d.]+%\) Table (\w+) \((\d+) sec", text):
        last[m.group(2).lower()] = (m.group(2).lower(), int(m.group(1)), float(m.group(3)))
    total = None
    for m in re.finditer(r"(\d+)/\d+ rows \([\d.]+%\) on total estimated data \((\d+) sec", text):
        total = float(m.group(2))
    return list(last.values()), total


def p_pgloader(text: str):
    items, total, errors = [], None, 0
    for line in text.splitlines():
        m = re.match(r"\s*stg_\w+\.\"?(\w+)\"?\s+(\d+)\s+(\d+)\s+.*?([\d.]+)s\s*$", line)
        if m:
            items.append((m.group(1), int(m.group(3)), float(m.group(4))))
            errors += int(m.group(2))
        m = re.match(r"\s*Total import time\s+(\S+)\s+(\d+)\s+.*?([\d.]+)s\s*$", line)
        if m:
            total = float(m.group(3))
    return items, total, errors


def p_stage(text: str):
    items, cur = [], None
    for line in text.splitlines():
        m = re.match(r"^== kipia\.(\w+)", line.strip())
        if m:
            cur = m.group(1)
            continue
        m = re.match(r"^Time: ([\d.]+) ms", line.strip())
        if m and cur:
            items.append((cur, float(m.group(1)) / 1000))
            cur = None
    return items


def main():
    kind, path = sys.argv[1], Path(sys.argv[2])
    title = sys.argv[3] if len(sys.argv) > 3 else ""
    if not path.exists():
        print(f"  {DIM}(нет файла {path}){RESET}")
        return
    text = path.read_text(encoding="utf-8", errors="replace")
    if kind in ("sqlldr", "mysql", "mssql"):
        items = {"sqlldr": p_sqlldr, "mysql": p_mysql, "mssql": p_mssql}[kind](text)
        if items:
            print(table_summary(title, items, with_time=False))
    elif kind == "ora2pg":
        items, total = p_ora2pg(text)
        if items:
            print(table_summary(title, items, total_sec=total,
                                note="время по таблицам ora2pg округляет до секунд; таблицы идут параллельно (-j 4)"))
    elif kind == "pgloader":
        items, total, errors = p_pgloader(text)
        if items:
            ok = f"{GREEN}ошибок: 0{RESET}" if errors == 0 else f"{RED}ошибок: {errors}{RESET}"
            print(table_summary(title, items, total_sec=total,
                                note=f"pgloader → промежуточная схема; {ok}; таблицы копируются параллельно"))
    elif kind == "stage":
        items = p_stage(text)
        if items:
            s = sorted(items, key=lambda x: -x[1])
            rows = [[t, f"{sec:.2f}"] for t, sec in s[:3]]
            rest = s[3:]
            if rest:
                rows.append([f"прочие таблицы ({len(rest)})", f"{sum(x[1] for x in rest):.2f}"])
            print(box(title, ["таблица", "сек"], rows,
                      [f"ИТОГО (таблиц: {len(items)})", f"{sum(x[1] for x in items):.2f}"],
                      note="INSERT … SELECT с приведением типов: uuid, boolean, interval, timestamptz, ltree"))


if __name__ == "__main__":
    main()
