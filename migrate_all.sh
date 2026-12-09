#!/usr/bin/env bash
# ===========================================================================
#  Миграция Oracle, MySQL и MS SQL -> PostgreSQL с замером скорости.
#  Каждый источник содержит всю модель (41 таблица) и переносится в свою
#  базу PostgreSQL: kipia_oracle, kipia_mysql, kipia_mssql.
#
#    ./migrate_all.sh                  — все этапы по порядку
#    ./migrate_all.sh <этап> [источник] — один этап (для всех источников или одного):
#        gen        генерация данных (MEAS_MINUTES=24 -> ~10 млн строк, 240 -> ~1 млн)
#        sources    схема, код и данные в Oracle, MySQL, MS SQL (время загрузки — в замерах)
#        precheck   предмиграционные проверки (ожидаются нули)
#        assess     оценка и черновой экспорт ora2pg
#        target     три целевые базы PostgreSQL (схема kipia + код)
#        data       перенос штатными утилитами: ora2pg / pgloader / pgloader
#        link       пост-обработка: identity, MV, ANALYZE, проверка FK
#        validate   сверка: строки, контрольные суммы, ключи; сравнение трёх баз
#        tests      дымовые тесты кода в каждой базе
#        bench      повторный перенос единым загрузчиком (одинаковый путь для всех)
#        report     сводка замеров -> report/bench.md
#    ./migrate_all.sh demo             — все этапы с паузой перед каждым
#  Пример: ./migrate_all.sh data mysql
#
#  В терминале — заголовки этапов, шаги с отметкой ✔/✖ и временем, сводки
#  утилит и наших скриптов. Полный вывод каждой команды — logs/raw/,
#  вывод этапа целиком — logs/<время>_<этап>.log, замеры — logs/bench.csv.
#  VERBOSE=1 ./migrate_all.sh ... — показывать в терминале полный вывод.
#  Перед запуском:  docker compose up -d --wait
# ===========================================================================
set -euo pipefail
cd "$(dirname "$0")"
# Git Bash на Windows иначе превращает /opt/kipia/... в C:/Program Files/Git/opt/...
export MSYS_NO_PATHCONV=1

DC="docker compose"
MEAS_MINUTES="${MEAS_MINUTES:-24}"
VERBOSE="${VERBOSE:-0}"
ORA_SYS="system/Oracle_2026@//localhost:1521/FREEPDB1"
ORA_APP="kipia/Kipia_2026@//localhost:1521/FREEPDB1"
SQLCMD="/opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P Kipia_2026! -C -b -I"
MYSQL="mysql -uroot -pKipia_2026 --default-character-set=utf8mb4"
ALL_SRC=(oracle mysql mssql)
SRC=("${ALL_SRC[@]}")
declare -A NAME=([oracle]="Oracle" [mysql]="MySQL" [mssql]="MS SQL")
declare -A TOOL=([oracle]="ora2pg" [mysql]="pgloader" [mssql]="pgloader")

B=$'\033[1;34m'; G=$'\033[1;32m'; R=$'\033[1;31m'; Y=$'\033[1;33m'; C=$'\033[1;36m'; D=$'\033[2m'; N=$'\033[0m'
RULE="━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
RAW=logs/raw
STAGE_ID="${STAGE_ID:-manual}"
RAW_N=0
LAST_RAW=""

now() { date +%s.%N; }
sec() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.1f", b - a }'; }   # bc в Git Bash нет
dur() {                                                                 # 75.3 -> «1 мин 15 с»
  awk -v a="$1" -v b="$2" 'BEGIN { s = b - a; if (s < 60) printf "%.1f с", s;
                                   else printf "%d мин %02d с", int(s / 60), int(s % 60) }'
}
psql_t() { $DC exec -T tools psql -X -v ON_ERROR_STOP=1 "$@"; }
pp() { $DC exec -T tools python3 migration/common/pretty.py "$@" || true; }   # сводка по журналу
quiet_filter() { sed -u '/Using a password on the command line interface can be insecure/d'; }

stage_head() {
  STAGE_T0=$(now)
  printf '\n%s%s\n ▶ %s%s   %s%s%s\n%s%s%s\n' "$B" "$RULE" "$1" "$N" "$D" "$(date '+%d.%m.%Y %H:%M:%S')" "$N" "$B" "$RULE" "$N"
}
stage_foot() { printf '%s ■ этап завершён за %s%s\n' "$B" "$(dur "$STAGE_T0" "$(now)")" "$N"; }
sub() { printf '\n %s%s%s\n' "$C" "$1" "$N"; }                         # подзаголовок (источник)
info() { printf '    %s%s%s\n' "$D" "$1" "$N"; }

# step "описание" команда...  — вывод команды в logs/raw/, на экран: ✔/✖ и время.
# STEP_SHOW=1 — вывод команды показать на экране (для наших скриптов со сводками).
step() {
  local desc="$1"; shift
  local t0 rc=0
  mkdir -p "$RAW"
  RAW_N=$((RAW_N + 1))
  LAST_RAW="$RAW/${STAGE_ID}_$(printf '%02d' "$RAW_N").log"
  t0=$(now)
  if [[ "$VERBOSE" == 1 || "${STEP_SHOW:-0}" == 1 ]]; then
    printf '  ▸ %s\n' "$desc"
    { "$@" 2>&1 | quiet_filter | tee "$LAST_RAW"; } || rc=$?
  else
    printf '  ▸ %s … ' "$desc"
    { "$@" 2>&1 | quiet_filter > "$LAST_RAW"; } || rc=$?
  fi
  local el; el=$(sec "$t0" "$(now)")
  local shown=0; [[ "$VERBOSE" == 1 || "${STEP_SHOW:-0}" == 1 ]] && shown=1
  if [[ $rc == 0 ]]; then
    if [[ $shown == 1 ]]; then printf '  %s✔ %s — %s с%s\n' "$G" "$desc" "$el" "$N"
    else printf '%s✔ %s с%s\n' "$G" "$el" "$N"; fi
  else
    if [[ $shown == 1 ]]; then printf '  %s✖ %s — ошибка (%s с)%s\n' "$R" "$desc" "$el" "$N"
    else printf '%s✖ ошибка (%s с)%s\n' "$R" "$el" "$N"; fi
    printf '    %sконец вывода (%s):%s\n' "$D" "$LAST_RAW" "$N"
    tail -n 25 "$LAST_RAW" | sed 's/^/    │ /'
  fi
  STEP_SEC="$el"
  return $rc
}
show() { STEP_SHOW=1 step "$@"; }

# Замер: bench <источник> <способ> <фаза> <описание> <команда...>
# Строка в logs/bench.csv: время, источник, способ, фаза, секунды, строк в цели, итог
bench() {
  local src="$1" method="$2" phase="$3" desc="$4"; shift 4
  local rows="" rc=0
  step "$desc" "$@" || rc=$?
  if [[ "$phase" == transfer ]]; then
    rows=$(psql_t -d "kipia_$src" -Atc "SELECT sum(n_rows) FROM migr.table_stats()" 2>/dev/null || echo "")
  fi
  mkdir -p logs
  [[ -f logs/bench.csv ]] || echo "ts,source,method,phase,seconds,rows,status" > logs/bench.csv
  printf '%s,%s,%s,%s,%s,%s,%s\n' "$(date '+%F %T')" "$src" "$method" "$phase" \
    "$STEP_SEC" "$rows" "$([[ $rc == 0 ]] && echo ok || echo FAIL)" >> logs/bench.csv
  if [[ -n "$rows" && "$rows" != 0 ]]; then
    printf '    %s⏱  замер: %s · %s — %s с, %s строк, %s строк/с%s\n' "$Y" "${NAME[$src]}" "$method" "$STEP_SEC" \
      "$(printf "%'d" "$rows" 2>/dev/null | tr ',' ' ' || echo "$rows")" \
      "$(awk -v n="$rows" -v s="$STEP_SEC" 'BEGIN { if (s > 0) printf "%d", n / s; else print "—" }')" "$N"
  else
    printf '    %s⏱  замер: %s · %s — %s с%s\n' "$Y" "${NAME[$src]}" "$method" "$STEP_SEC" "$N"
  fi
  return $rc
}
created() { grep -cE "(created|altered)\.$" "$1" 2>/dev/null || true; }

# ---------------------------------------------------------------- 0. данные
gen() {
  stage_head "0. ГЕНЕРАЦИЯ СИНТЕТИЧЕСКИХ ДАННЫХ (шаг телеметрии $MEAS_MINUTES мин)"
  show "генератор: одни и те же данные в трёх форматах (CSV / TSV / TSV UTF-16)" \
    $DC exec -T tools python3 generator/generate.py --meas-minutes "$MEAS_MINUTES"
  $DC exec -T tools chmod -R a+rwX data
  stage_foot
}

# ---------------------------------------------------------------- 1. источники
src_oracle() {
  sub "Oracle 23ai · схема KIPIA"
  step "пользователь KIPIA и права" $DC exec -T oracle sqlplus -s "$ORA_SYS" @/opt/kipia/source/oracle/00_create_user.sql
  step "схема: 41 таблица, ограничения, индексы, секции" $DC exec -T oracle sqlplus -s "$ORA_APP" @/opt/kipia/source/oracle/01_schema.sql
  info "объектов создано: $(created "$LAST_RAW")"
  step "код: пакет, триггеры, представления, MV, процедуры" $DC exec -T oracle sqlplus -s "$ORA_APP" @/opt/kipia/source/oracle/02_code.sql
  info "объектов создано: $(created "$LAST_RAW")"
  bench oracle sqlldr source_load "загрузка данных SQL*Loader (measurement — direct path)" \
    $DC exec -T -e ORA_CONN="$ORA_APP" oracle bash -c 'cd /opt/kipia/data/oracle && ./load.sh'
  pp sqlldr "$LAST_RAW" "SQL*Loader → Oracle (схема KIPIA)"
}
src_mysql() {
  sub "MySQL 8.0 · база kipia"
  step "схема: 41 таблица, ограничения, индексы" bash -c "$DC exec -T mysql $MYSQL < source/mysql/01_schema.sql"
  bench mysql load_data source_load "загрузка данных LOAD DATA INFILE" \
    $DC exec -T mysql $MYSQL kipia -e "source /opt/kipia/data/mysql/load.sql"
  pp mysql "$LAST_RAW" "LOAD DATA → MySQL (база kipia)"
  # триггеры — после загрузки: LOAD DATA их бы запускал, а отключить триггер в MySQL нельзя
  step "код: триггеры, процедуры, функции, представления (после загрузки)" \
    bash -c "$DC exec -T mysql $MYSQL kipia < source/mysql/02_code.sql"
}
src_mssql() {
  sub "SQL Server 2022 · база Kipia"
  step "схема: 41 таблица, секционирование, ограничения, индексы" $DC exec -T mssql $SQLCMD -i /opt/kipia/source/mssql/01_schema.sql
  step "код: триггеры, схема maint, функции, представления" $DC exec -T mssql $SQLCMD -d Kipia -i /opt/kipia/source/mssql/02_code.sql
  bench mssql bulk_insert source_load "загрузка данных BULK INSERT (TABLOCK, UTF-16)" \
    $DC exec -T mssql $SQLCMD -d Kipia -i /opt/kipia/data/mssql/load.sql
  pp mssql "$LAST_RAW" "BULK INSERT → SQL Server (база Kipia)"
}
sources() {
  [[ -f data/counts.json ]] || gen
  stage_head "1. ИСХОДНЫЕ БАЗЫ: СХЕМА, КОД И ДАННЫЕ"
  local failed=()
  for s in "${SRC[@]}"; do
    # отдельный процесс: внутри него set -e работает, а сбой не прерывает другие источники
    STAGE_ID="${STAGE_ID}_$s" "$0" _src "$s" || { failed+=("$s"); printf '  %s✖ источник %s загружен с ошибкой%s\n' "$R" "$s" "$N"; }
  done
  stage_foot
  if (( ${#failed[@]} )); then printf '%s!!! не загружены: %s%s\n' "$R" "${failed[*]}" "$N"; return 1; fi
}

# ---------------------------------------------------------------- 2. проверки
precheck() {
  stage_head "2. ПРЕДМИГРАЦИОННЫЕ ПРОВЕРКИ (во всех строках ожидаются нули)"
  for s in "${SRC[@]}"; do
    sub "${NAME[$s]}"
    case $s in
      oracle) show "migration/oracle/10_precheck.sql" $DC exec -T oracle sqlplus -s "$ORA_APP" @/opt/kipia/migration/oracle/10_precheck.sql ;;
      mysql)  show "migration/mysql/10_precheck.sql" bash -c "$DC exec -T mysql $MYSQL -t < migration/mysql/10_precheck.sql" ;;
      mssql)  show "migration/mssql/10_precheck.sql" $DC exec -T mssql $SQLCMD -d Kipia -i /opt/kipia/migration/mssql/10_precheck.sql ;;
    esac
  done
  stage_foot
}

assess() {
  stage_head "3. ОЦЕНКА СЛОЖНОСТИ И ЧЕРНОВОЙ ЭКСПОРТ СХЕМЫ (ora2pg)"
  step "перекомпиляция схемы Oracle" bash -c "echo 'EXEC DBMS_UTILITY.COMPILE_SCHEMA(schema => USER, compile_all => FALSE)' | $DC exec -T oracle sqlplus -s $ORA_APP"
  step "ora2pg SHOW_REPORT --estimate_cost" $DC exec -T tools migration/oracle/run_ora2pg.sh assess
  if [[ -f migration/oracle/reports/assessment.txt ]]; then
    awk -F'\t' -v c="$C" -v n="$N" '
      /^Schema\t/ { printf "    %sсхема: %s%s\n", c, $2, n }
      /^Size\t/   { printf "    %sобъём: %s%s\n", c, $2, n }
      /^Total\t/  { split($5, a, " means "); sub(/\. The migration.*/, "", a[2]); printf "    %sобъектов: %s · оценка: %s ед. (%s)%s\n", c, $2, $4, a[2], n }
      /^Migration level :/ { printf "    %sуровень миграции: %s%s\n", c, substr($0, index($0, ":") + 2), n }
    ' migration/oracle/reports/assessment.txt
  fi
  bench oracle ora2pg schema_export "ora2pg: черновой экспорт DDL и кода (TABLE … PROCEDURE)" \
    $DC exec -T tools migration/oracle/run_ora2pg.sh export
  info "черновики: migration/oracle/out/*.sql — сравниваются с выверенной схемой target/postgresql"
  stage_foot
}

# ---------------------------------------------------------------- 4. цель
target() {
  stage_head "4. ЦЕЛЕВЫЕ БАЗЫ PostgreSQL 18: ВЫВЕРЕННАЯ СХЕМА kipia И КОД"
  for s in "${SRC[@]}"; do
    sub "kipia_$s  ←  ${NAME[$s]}"
    step "база, расширения, ci-коллация" psql_t -q -d postgres -v db="kipia_$s" -f target/postgresql/00_database.sql
    step "служебная схема migr" psql_t -q -d "kipia_$s" -f target/postgresql/01_migr_utils.sql
    step "схема kipia: 41 таблица, ключи, CHECK, EXCLUDE, секции" psql_t -q -d "kipia_$s" -f target/postgresql/02_schema.sql
    step "код: триггеры, функции, pkg_maintenance, представления, MV" psql_t -q -d "kipia_$s" -f target/postgresql/03_code.sql
    info "$(psql_t -d "kipia_$s" -Atc "
      SELECT format('таблиц %s · секций %s · представлений %s · функций/процедур %s · триггеров %s',
        (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
          WHERE n.nspname = 'kipia' AND c.relkind IN ('r','p') AND NOT c.relispartition),
        (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
          WHERE n.nspname = 'kipia' AND c.relispartition),
        (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
          WHERE n.nspname = 'kipia' AND c.relkind IN ('v','m')),
        (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname IN ('kipia','pkg_maintenance')),
        (SELECT count(*) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
           JOIN pg_namespace n ON n.oid = c.relnamespace
          WHERE n.nspname = 'kipia' AND NOT t.tgisinternal AND NOT c.relispartition))")"
  done
  stage_foot
}

# ---------------------------------------------------------------- 5. перенос утилитами
prepare_target() {      # очистить kipia и выключить триггеры (в т. ч. FK) на время переноса
  psql_t -q -d "kipia_$1" -f target/postgresql/01_migr_utils.sql
  psql_t -q -d "kipia_$1" -c "CALL migr.truncate_schema('kipia');" -c "CALL migr.set_triggers('kipia', false);"
}
finish_target() { psql_t -q -d "kipia_$1" -c "CALL migr.set_triggers('kipia', true);"; }

tool_oracle() {
  $DC exec -T tools migration/oracle/run_ora2pg.sh data
  # путь '/1/2/' столбец ltree как есть не примет — 16 строк категорий переносит единый загрузчик
  $DC exec -T tools python3 migration/uniload.py --source oracle --tables part_category \
    --method ora2pg --bench logs/bench_tables.csv
}
tool_mysql() { $DC exec -T tools migration/mysql/run_pgloader.sh; }
tool_mssql() {
  $DC exec -T tools migration/mssql/run_pgloader.sh
  # hierarchyid pgloader не читает; decimal(9,6) читает с потерей точности —
  # эти две таблицы (16 и 60 строк) переносит единый загрузчик
  $DC exec -T tools python3 migration/uniload.py --source mssql --tables part_category facility \
    --method pgloader --bench logs/bench_tables.csv
}
data() {
  stage_head "5. ПЕРЕНОС ДАННЫХ ШТАТНЫМИ УТИЛИТАМИ (ora2pg · pgloader · pgloader)"
  for s in "${SRC[@]}"; do
    local tool="${TOOL[$s]}"
    sub "${NAME[$s]} → kipia_$s  ·  $tool"
    step "очистка kipia, триггеры и FK-триггеры выключены" prepare_target "$s"
    if bench "$s" "$tool" transfer "$tool: перенос данных" "tool_$s"; then
      case $s in
        oracle) pp ora2pg migration/oracle/out/copy.log "ora2pg -t COPY: Oracle → kipia_oracle"
                info "+ part_category (16 строк, путь /1/2/ → ltree) — единый загрузчик" ;;
        mysql)  pp pgloader migration/mysql/out/pgloader.summary.txt "pgloader: MySQL → kipia_mysql.stg_mysql"
                pp stage migration/mysql/out/stage_to_target.log "20_stage_to_target.sql: stg_mysql → kipia" ;;
        mssql)  pp pgloader migration/mssql/out/pgloader.summary.txt "pgloader: SQL Server → kipia_mssql.stg_mssql"
                pp stage migration/mssql/out/stage_to_target.log "20_stage_to_target.sql: stg_mssql → kipia"
                info "+ part_category (hierarchyid) и facility (decimal: pgloader теряет точность) — единый загрузчик" ;;
      esac
    else
      printf '  %s!!! %s не справился — данные переносит единый загрузчик (в замерах отмечено FAIL)%s\n' "$R" "$tool" "$N"
      step "повторная очистка kipia" prepare_target "$s"
      STEP_SHOW=1 bench "$s" uniload transfer "единый загрузчик (резервный путь)" \
        $DC exec -T tools python3 migration/uniload.py --source "$s"
    fi
    step "триггеры включены" finish_target "$s"
  done
  $DC exec -T tools python3 validation/bench.py tools-tables "${SRC[@]}" >/dev/null 2>&1 || true
  stage_foot
}

link() {
  stage_head "6. ПОСТ-ОБРАБОТКА: identity, материализованное представление, ANALYZE, проверка FK"
  for s in "${SRC[@]}"; do
    sub "kipia_$s"
    bench "$s" postgres post_load "migr.post_load(): identity, REFRESH MV, ANALYZE" psql_t -d "kipia_$s" -c "CALL migr.post_load();"
    step "migr.check_foreign_keys(): ссылки после загрузки с выключенными FK" \
      psql_t -d "kipia_$s" -Atc "SELECT count(*) || '|' || coalesce(sum(orphans), 0) FROM migr.check_foreign_keys()"
    local fk; fk=$(tail -n 1 "$LAST_RAW")
    if [[ "${fk#*|}" == 0 ]]; then info "внешних ключей проверено: ${fk%|*} · «висячих» ссылок: 0"
    else printf '    %s«висячих» ссылок: %s%s\n' "$R" "${fk#*|}" "$N"; fi
  done
  stage_foot
}

validate() {
  stage_head "7. СВЕРКА: строки, контрольные суммы, ключи; три базы между собой"
  for s in "${SRC[@]}"; do
    sub "${NAME[$s]} → kipia_$s"
    show "validation/validate.py all --source $s" \
      $DC exec -T tools python3 validation/validate.py all --source "$s" --report "validation/report_$s.md" || true
  done
  sub "kipia_oracle · kipia_mysql · kipia_mssql"
  show "validation/validate.py cross" \
    $DC exec -T tools python3 validation/validate.py cross --report validation/report_cross.md || true
  stage_foot
}

tests() {
  stage_head "8. ДЫМОВЫЕ ТЕСТЫ ПЕРЕНЕСЁННОГО КОДА (триггеры, функции, ограничения)"
  for s in "${SRC[@]}"; do
    step "kipia_$s: 90_smoke_tests.sql" psql_t -d "kipia_$s" -f target/postgresql/90_smoke_tests.sql || true
    local res; res=$(grep -E "^ +[0-9]+ \| +[0-9]+$" "$LAST_RAW" | tail -n 1 | tr -s ' ')
    local pass fail; pass=$(echo "$res" | cut -d'|' -f1 | tr -d ' '); fail=$(echo "$res" | cut -d'|' -f2 | tr -d ' ')
    if [[ "$fail" == 0 && -n "$pass" ]]; then info "тестов пройдено: $pass · не пройдено: 0"
    else printf '    %sпройдено: %s · не пройдено: %s%s\n' "$R" "${pass:-?}" "${fail:-?}" "$N"
         grep -E "FAIL" "$LAST_RAW" | head -n 5 | sed 's/^/    │ /'; fi
  done
  stage_foot
}

# ---------------------------------------------------------------- 9. единый загрузчик
bench_stage() {
  stage_head "9. КОНТРОЛЬНЫЙ ЗАМЕР: ЕДИНЫЙ ЗАГРУЗЧИК (одинаковый путь для всех источников)"
  for s in "${SRC[@]}"; do
    sub "${NAME[$s]} → kipia_$s"
    STEP_SHOW=1 bench "$s" uniload transfer "uniload.py: SELECT пачками → COPY" \
      $DC exec -T tools python3 migration/uniload.py --source "$s" --bench logs/bench_tables.csv
    bench "$s" postgres post_load "migr.post_load()" psql_t -d "kipia_$s" -c "CALL migr.post_load();"
    step "сверка числа строк" $DC exec -T tools python3 validation/validate.py counts --source "$s" || true
  done
  stage_foot
}

report() {
  stage_head "10. ИТОГ: СКОРОСТЬ ПЕРЕНОСА (report/bench.md)"
  $DC exec -T tools python3 validation/bench.py report
  stage_foot
}

# Каждый этап пишет вывод в logs/<время>_<этап>.log
run() {
  mkdir -p logs
  export STAGE_ID; STAGE_ID="$(date +%Y%m%d_%H%M%S)_$1"
  local log="logs/${STAGE_ID}.log"
  local fn="$1"; [[ $fn == bench ]] && fn=bench_stage
  "$fn" 2>&1 | tee "$log"
  printf '%s(вывод этапа: %s; полный вывод команд: %s/%s_*)%s\n' "$D" "$log" "$RAW" "$STAGE_ID" "$N"
}
ALL=(gen sources precheck assess target data link validate tests bench report)
if [[ -n "${2:-}" ]]; then SRC=("$2"); fi
case "${1:-}" in
  _src) "src_$2"; exit ;;          # служебный: загрузка одного источника (вызывается из sources)
  "")   T_ALL=$(now)
        for s in "${ALL[@]}"; do run "$s"; done
        printf '\n%s%s\n ★ МИГРАЦИЯ ЗАВЕРШЕНА: все этапы за %s\n%s%s\n' "$G" "$RULE" "$(dur "$T_ALL" "$(now)")" "$RULE" "$N" ;;
  demo) for s in "${ALL[@]}"; do
          read -r -p $'\n>>> Следующий этап: '"$s"$'. Enter — запустить, Ctrl+C — прервать ' _
          run "$s"
        done ;;
  *)    run "$1" ;;
esac
