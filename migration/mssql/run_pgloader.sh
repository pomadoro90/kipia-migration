#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Миграция MS SQL (Kipia.dbo) -> PostgreSQL (kipia_mssql.kipia):
#   1) pgloader переносит структуру и данные в промежуточную схему stg_mssql;
#   2) 20_stage_to_target.sql раскладывает строки по выверенной схеме kipia
#      (snake_case, uuid, boolean, interval из минут, timestamptz).
# PartCategory (hierarchyid) переносит uniload.py (см. migrate_all.sh).
# Код возврата 1 — pgloader не справился (migrate_all.sh тогда переносит
# данные единым загрузчиком и отмечает это в замерах).
# ---------------------------------------------------------------------------
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"

export MSSQL_HOST="${MSSQL_HOST:-mssql}" MSSQL_PORT="${MSSQL_PORT:-1433}"
export MSSQL_USER="${MSSQL_USER:-sa}" MSSQL_PASSWORD="${MSSQL_PASSWORD:-Kipia_2026!}"
export PG_HOST="${PG_HOST:-postgres}" PG_PORT="${PG_PORT:-5432}" PG_DB="${PG_DB:-kipia_mssql}"
export PG_USER="${PG_USER:-postgres}" PG_PASSWORD="${PG_PASSWORD:-postgres}"
# FreeTDS: протокол 7.4 и кодировка клиента UTF-8 (иначе ISO-8859-1: кириллица -> '?')
export TDSVER=7.4
export FREETDSCONF="$here/freetds.conf"

mkdir -p "$here/out"
echo "pgloader: SQL Server -> $PG_DB.stg_mssql ..."
pgloader --logfile "$here/out/pgloader.log" "$here/pgloader.load" 2>&1 | tee "$here/out/pgloader.summary.txt" || true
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
