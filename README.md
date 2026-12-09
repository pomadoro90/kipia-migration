# Миграция Oracle, MySQL и MS SQL → PostgreSQL: перенос и скорость

Курсовой проект «Свободные БД». Одна и та же нормализованная модель
«КИПиА газотранспортного предприятия» (41 таблица, ~10 млн строк) целиком
развёрнута в **трёх** исходных СУБД — в каждой в её «родном» стиле — и каждая
по отдельности переносится в PostgreSQL 18 со всеми данными, типами,
ключами, представлениями, триггерами и процедурами. Цель — сравнить
скорость переноса из разных СУБД.

| источник | где | стиль | цель в PostgreSQL |
|---|---|---|---|
| Oracle 23ai Free | схема `KIPIA` | `EMPLOYEE_ABSENCE`, пакет PL/SQL, INTERVAL-секции | база `kipia_oracle`, схема `kipia` |
| MySQL 8.0 | база `kipia` | `employee_absence`, процедуры `maint_*`, JSON, TIME | база `kipia_mysql`, схема `kipia` |
| SQL Server 2022 | база `Kipia`, `dbo` | `EmployeeAbsence`, схема `maint`, hierarchyid, секции | база `kipia_mssql`, схема `kipia` |

Цель во всех трёх базах одинаковая (одни и те же DDL и код) — это условие
честного сравнения.

## Как измеряется скорость

Для каждого источника данные переносятся **двумя способами**:

1. **Штатная утилита**: ora2pg (Oracle) и pgloader (MySQL, MS SQL). pgloader
   сам переносит структуру и данные в промежуточную схему `stg_*`, затем
   SQL раскладывает строки по выверенной схеме `kipia`.
2. **Единый загрузчик** `migration/uniload.py`: одна программа для всех трёх
   источников (SELECT пачками → COPY, чтение и запись параллельно). Разница во
   времени здесь — это скорость выдачи данных самой СУБД и её драйвером.

Отдельно замеряются загрузка данных в источники (SQL*Loader, LOAD DATA,
BULK INSERT) и пост-обработка в PostgreSQL. Всё пишется в `logs/bench.csv`
и `logs/bench_tables.csv`, сводка — `report/bench.md`.

## Запуск

Нужно: Docker Desktop (память ≥ 8 ГБ, диск ≈ 15 ГБ), Git Bash на Windows.

```bash
docker compose up -d --build --wait     # первый раз: сборка tools и старт Oracle, 5–15 мин
./migrate_all.sh                        # всё по порядку
```

Или по этапам (каждый можно повторить, можно для одного источника):

```bash
./migrate_all.sh gen                    # данные: MEAS_MINUTES=240 ./migrate_all.sh gen — быстрая версия ~1 млн
./migrate_all.sh sources                # схема + код + данные в Oracle, MySQL, MS SQL
./migrate_all.sh precheck               # проверки «до переноса» (ожидаются нули)
./migrate_all.sh assess                 # отчёт-оценка и черновой экспорт ora2pg
./migrate_all.sh target                 # базы kipia_oracle / kipia_mysql / kipia_mssql
./migrate_all.sh data                   # перенос утилитами (ora2pg, pgloader)
./migrate_all.sh link                   # identity, MV, ANALYZE, проверка FK
./migrate_all.sh validate               # строки, контрольные суммы, ключи + сравнение трёх баз
./migrate_all.sh tests                  # 35 дымовых тестов кода в каждой базе
./migrate_all.sh bench                  # перенос единым загрузчиком (тот же путь для всех)
./migrate_all.sh report                 # сводка скорости -> report/bench.md
./migrate_all.sh data mysql             # один этап для одного источника
./migrate_all.sh demo                   # всё по порядку с паузой перед этапом
```

**Что видно в терминале.** Каждый этап начинается с заголовка (номер, название,
время), каждый шаг отмечается ✔ или ✖ со временем выполнения. Результаты утилит
и наших скриптов показываются компактными таблицами: SQL*Loader / LOAD DATA /
BULK INSERT, ora2pg, pgloader, раскладка staging → kipia, единый загрузчик,
сверка, итог по скорости. Для слайдов достаточно скриншотов этих таблиц.

- `logs/<время>_<этап>.log` — всё, что было на экране за этап;
- `logs/raw/<время>_<этап>_NN.log` — полный вывод каждой команды (в т. ч. утилит);
- `VERBOSE=1 ./migrate_all.sh <этап>` — показывать полный вывод прямо в терминале.

## Состав

```
generator/spec.py            модель: 41 таблица, виды значений, имена в каждой СУБД
generator/generate.py        синтетические данные -> data/oracle, data/mysql, data/mssql
source/oracle|mysql|mssql/   схема (01_schema.sql) и хранимый код (02_code.sql) источников
target/postgresql/           00_database (параметр db), 01_migr_utils, 02_schema, 03_code, 90_smoke_tests
migration/oracle/            ora2pg.conf, run_ora2pg.sh, 10_precheck.sql
migration/mysql/             pgloader.load, run_pgloader.sh, 20_stage_to_target.sql, 10_precheck.sql
migration/mssql/             pgloader.load, run_pgloader.sh, freetds.conf, 20_stage_to_target.sql, 10_precheck.sql
migration/common/stage_sql.py  генератор 20_stage_to_target.sql (staging -> kipia)
migration/uniload.py         единый загрузчик для всех источников
validation/validate.py       сверка источник -> цель (counts/checksums/keys) и трёх целей между собой
validation/bench.py          разбор журналов утилит и сводка замеров
migration/common/pretty.py   компактные таблицы-сводки для терминала
```

## Что важно знать

- **Нормализация.** Во всех трёх источниках и в цели — одни и те же отношения
  и потенциальные ключи. `validate.py keys` сравнивает ключи по каталогам СУБД
  (а не по тексту DDL), `validate.py cross` — данные трёх целевых баз между собой.
- **Что утилиты не переносят сами:** категории запчастей (hierarchyid в MS SQL,
  путь `/1/2/` в Oracle → `ltree`) — 16 строк переносит единый загрузчик;
  триггеры, процедуры и представления — вручную (`target/postgresql/03_code.sql`,
  в шапке — таблица соответствия объектов трёх СУБД и PostgreSQL).
- **MySQL и pgloader 3.6:** нужны `mysql_native_password` (задано в
  docker-compose.yml) и `character_set_results = 'utf8mb3'` в pgloader.load —
  иначе pgloader падает на коллациях MySQL 8 с номером > 254.
- **MySQL не умеет отключать триггеры** — его код создаётся после загрузки
  данных; секционированная таблица в MySQL не может иметь FK, поэтому
  `measurement` там не секционирована.
- Если утилита завершилась ошибкой, этап `data` переносит данные единым
  загрузчиком и отмечает в `logs/bench.csv` строку утилиты как `FAIL`.

## Проверено на этом этапе

MySQL-ветка проверена целиком на MySQL 8.0 + PostgreSQL 18 + pgloader 3.6.10:
схема и код MySQL, LOAD DATA, pgloader → staging → kipia, единый загрузчик,
сверка (данные 39/39 таблиц, ключи 41/41), 35/35 тестов. Ветки Oracle и
MS SQL написаны по той же модели и отлаженным ранее приёмам, но запускаются
впервые на вашем стенде.
