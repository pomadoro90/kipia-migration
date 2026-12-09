#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Миграция Oracle (KIPIA) -> PostgreSQL (kipia_oracle.kipia) с помощью Ora2Pg.
#   ./run_ora2pg.sh assess   — версия, отчёт-оценка стоимости миграции
#   ./run_ora2pg.sh export   — черновой экспорт DDL и кода для ревью (out/)
#   ./run_ora2pg.sh data     — перенос данных в выверенные таблицы (COPY)
# Целевая схема и код к шагу data уже должны быть созданы скриптами
# target/postgresql/00..03 (см. migrate_all.sh в корне проекта).
# ---------------------------------------------------------------------------
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here"

export ORA_HOST="${ORA_HOST:-oracle}" ORA_PORT="${ORA_PORT:-1521}" ORA_SERVICE="${ORA_SERVICE:-FREEPDB1}"
export ORA_USER="${ORA_USER:-kipia}" ORA_PASSWORD="${ORA_PASSWORD:-Kipia_2026}"
export PG_HOST="${PG_HOST:-postgres}" PG_PORT="${PG_PORT:-5432}" PG_DB="${PG_DB:-kipia_oracle}"
export PG_USER="${PG_USER:-postgres}" PG_PASSWORD="${PG_PASSWORD:-postgres}"
export OUT_DIR="$here/out"
mkdir -p "$OUT_DIR" reports
envsubst < ora2pg.conf > "$OUT_DIR/ora2pg.runtime.conf"
conf="$OUT_DIR/ora2pg.runtime.conf"
# Оценке и черновому экспорту PostgreSQL не нужен: с PG_DSN ora2pg подключается к базе
# kipia_oracle и пишет DDL прямо в неё, а не в файлы.
# Подключение к PostgreSQL оставляем только для переноса данных.
if [[ "${1:-}" != "data" ]]; then
  sed -i -E 's/^(PG_DSN|PG_USER|PG_PWD)[[:space:]]/# \1 (отключено для оценки и экспорта) /' "$conf"
fi
# Данные секционированной MEASUREMENT пишутся в родительскую таблицу: ora2pg иначе
# ищет в PostgreSQL секции с именами Oracle (SYS_P...), которых там нет.
if [[ "${1:-}" == "data" ]]; then
  printf '\nDISABLE_PARTITION 1\n' >> "$conf"
  # FULL_NAME — виртуальный столбец (в PostgreSQL — тоже вычисляемый): данные не переносятся
  printf 'MODIFY_STRUCT EMPLOYEE(EMPLOYEE_ID,PERSONNEL_NO,LAST_NAME,FIRST_NAME,MIDDLE_NAME,BIRTH_DATE,HIRE_DATE,POSITION_ID,ORG_UNIT_ID,EMAIL,IS_ACTIVE)\n' >> "$conf"
  # Путь категории '/1/2/' столбец ltree не примет как есть: эту таблицу (16 строк)
  # переносит единый загрузчик с преобразованием пути (migrate_all.sh, этап data)
  sed -i -E 's/^(EXCLUDE[[:space:]].*)$/\1 PART_CATEGORY/' "$conf"
fi
# SHOW_REPORT не допускает фильтров EXCLUDE/ALLOW («you can not use global filters ...»):
# для оценки анализируется вся схема
if [[ "${1:-}" == "assess" ]]; then
  sed -i -E 's/^(EXCLUDE)[[:space:]]/# \1 (отключено для SHOW_REPORT) /' "$conf"
fi

# ora2pg пишет текст фатальной ошибки в stdout, а в stderr — только «Aborting export...».
# Поэтому вывод сохраняем в файл и при ошибке показываем его конец.
o2p() {
  local out="$1"; shift
  if ! ora2pg -c "$conf" "$@" > "$out" 2>&1; then
    echo "!!! ora2pg $* завершился с ошибкой. Последние строки ($out):" >&2
    tail -n 40 "$out" >&2
    exit 1
  fi
}

case "${1:-}" in
  assess)
    ora2pg -c "$conf" -t SHOW_VERSION
    # Оценка: число объектов, «стоимость» конвертации в человеко-днях, уровень сложности A/B/C
    echo "Анализ схемы Oracle (обход словаря данных, обычно 3–10 минут)..."
    o2p reports/assessment.txt  -t SHOW_REPORT --estimate_cost
    echo "  готово: reports/assessment.txt; HTML-версия отчёта..."
    o2p reports/assessment.html -t SHOW_REPORT --estimate_cost --dump_as_html
    # Сопоставление типов столбцов, которое выберет ora2pg с текущими настройками
    echo "  готово: reports/assessment.html; сопоставление типов столбцов..."
    o2p reports/columns.txt -t SHOW_COLUMN
    echo "Отчёты: $here/reports/"
    ;;
  export)
    # Черновой результат — сравнивается с выверенными скриптами target/postgresql
    for t in TABLE SEQUENCE VIEW MVIEW TRIGGER PACKAGE PROCEDURE FUNCTION SYNONYM PARTITION; do
      echo "== $t"
      o2p "$OUT_DIR/${t,,}.log" -t "$t" -o "${t,,}.sql"
    done
    echo "Черновики: $OUT_DIR/ — сравнить: diff -u out/table.sql ../../target/postgresql/02_schema.sql"
    ;;
  data)
    # Только данные; триггеры в PostgreSQL на время загрузки выключает migrate_all.sh
    # (migr.set_triggers), чтобы trg_measurement_alarm не создал тревоги повторно.
    echo "Перенос данных Oracle -> PostgreSQL (около 10 млн строк)..."
    o2p "$OUT_DIR/copy.log" -t COPY -j 4
    tail -n 45 "$OUT_DIR/copy.log"
    ;;
  *)
    echo "usage: $0 assess|export|data" >&2; exit 2 ;;
esac
