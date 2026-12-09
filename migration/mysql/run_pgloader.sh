#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Миграция MySQL (kipia) -> PostgreSQL (kipia_mysql.kipia):
#   1) pgloader переносит структуру и данные в промежуточную схему stg_mysql;
#   2) 20_stage_to_target.sql раскладывает строки по выверенной схеме kipia
#      (uuid, boolean, interval, ltree, timestamptz).
# Целевая схема и код к этому моменту уже созданы (target/postgresql/00..03),
# триггеры kipia выключены (migrate_all.sh). Код возврата 1 — pgloader не справился.
# ---------------------------------------------------------------------------
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"

# pgloader подставляет {{VAR}} из окружения
export MYSQL_HOST="${MYSQL_HOST:-mysql}" MYSQL_PORT="${MYSQL_PORT:-3306}"
export MYSQL_USER="${MYSQL_USER:-kipia}" MYSQL_PASSWORD="${MYSQL_PASSWORD:-Kipia_2026}"
export PG_HOST="${PG_HOST:-postgres}" PG_PORT="${PG_PORT:-5432}" PG_DB="${PG_DB:-kipia_mysql}"
export PG_USER="${PG_USER:-postgres}" PG_PASSWORD="${PG_PASSWORD:-postgres}"

mkdir -p "$here/out"
echo "pgloader: MySQL -> $PG_DB.stg_mysql ..."
pgloader --logfile "$here/out/pgloader.log" "$here/pgloader.load" 2>&1 | tee "$here/out/pgloader.summary.txt" || true
# pgloader может завершиться с кодом 0 и при FATAL, и при отклонённых строках:
# проверяем вывод на FATAL/ERROR и итоговую строку (столбец errors)
if grep -Eq "^[0-9TZ:.-]+ (FATAL|ERROR) " "$here/out/pgloader.summary.txt" \
   || ! grep -q "Total import time" "$here/out/pgloader.summary.txt" \
   || ! awk '/Total import time/ { if ($4+0 > 0) bad = 1 } END { exit bad }' "$here/out/pgloader.summary.txt"; then
  echo "!!! pgloader завершился с ошибками (подробности: $here/out/pgloader.log)"
  exit 1
fi
echo "staging -> kipia (20_stage_to_target.sql) ..."
PGPASSWORD="$PG_PASSWORD" psql -X -q -v ON_ERROR_STOP=1 \
  -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$PG_DB" -f "$here/20_stage_to_target.sql" \
  | tee "$here/out/stage_to_target.log" | grep -E "^Time|^==" | paste - - | awk '{printf "  %-40s %10s ms\n", $2, $4}'
