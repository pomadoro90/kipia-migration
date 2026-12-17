# Миграция Oracle, MySQL и MS SQL → PostgreSQL

Учебный проект по курсу «Свободные БД»: одна и та же нормализованная модель
«КИПиА газотранспортного предприятия» (41 таблица, около 10 млн строк)
развёрнута в трёх исходных СУБД и по отдельности переносится в PostgreSQL 18.
Цель — сравнить скорость и трудоёмкость переноса из разных СУБД, сохранив
данные, типы, ключи, представления, триггеры и процедуры.

| Источник | Где | Стиль | Целевая база PostgreSQL |
|---|---|---|---|
| Oracle 23ai Free | схема `KIPIA` | `EMPLOYEE_ABSENCE`, пакет PL/SQL, INTERVAL-секции | `kipia_oracle`, схема `kipia` |
| MySQL 8.0 | база `kipia` | `employee_absence`, процедуры `maint_*`, JSON, TIME | `kipia_mysql`, схема `kipia` |
| SQL Server 2022 | база `Kipia`, схема `dbo` | `EmployeeAbsence`, схема `maint`, hierarchyid, секции | `kipia_mssql`, схема `kipia` |

Во всех трёх целевых базах создаётся одна и та же схема `kipia` — это условие
честного сравнения скорости.

## Как измеряется скорость

Данные каждого источника переносятся двумя независимыми способами:

1. **Штатная утилита**: ora2pg (Oracle) и pgloader (MySQL, MS SQL). pgloader
   сначала пишет в промежуточную схему `stg_*`, затем SQL раскладывает строки
   по выверенной схеме `kipia`.
2. **Единый загрузчик** `migration/uniload.py`: одна программа для всех трёх
   источников (SELECT пачками → очередь → COPY, чтение и запись параллельно).
   Здесь разница во времени — это в основном скорость выдачи данных самой СУБД
   и её драйвера, а не особенности конкретной утилиты.

Отдельно замеряются загрузка данных в источники (SQL*Loader, LOAD DATA,
BULK INSERT) и пост-обработка в PostgreSQL. Результаты пишутся в
`logs/bench.csv` и `logs/bench_tables.csv`, сводка — в `report/bench.md`.

## Запуск

Подробная пошаговая инструкция — в [`docs/RUN.md`](docs/RUN.md).

Требуется Docker Desktop (память ≥ 8 ГБ, диск ≈ 15 ГБ) и Git Bash на Windows.

```bash
docker compose up -d --build --wait     # первый запуск: сборка tools и старт Oracle, 5–15 мин
./migrate_all.sh                        # весь цикл
```

По этапам (каждый можно повторять, в том числе для одного источника):

```bash
./migrate_all.sh gen                    # данные; MEAS_MINUTES=240 ./migrate_all.sh gen — ~1 млн строк
./migrate_all.sh sources                # схема, код и данные в Oracle, MySQL, MS SQL
./migrate_all.sh precheck               # проверки «до переноса» (ожидаются нули)
./migrate_all.sh assess                 # отчёт-оценка и черновой экспорт ora2pg
./migrate_all.sh target                 # базы kipia_oracle / kipia_mysql / kipia_mssql
./migrate_all.sh data                   # перенос штатными утилитами
./migrate_all.sh link                   # identity, MV, ANALYZE, проверка FK
./migrate_all.sh validate               # строки, контрольные суммы, ключи + сравнение трёх баз
./migrate_all.sh tests                  # дымовые тесты кода в каждой базе
./migrate_all.sh bench                  # повторный перенос единым загрузчиком
./migrate_all.sh report                 # сводка скорости -> report/bench.md
./migrate_all.sh data mysql             # один этап для одного источника
./migrate_all.sh demo                   # все этапы с паузой перед каждым
```

**Что видно в терминале.** Этап начинается с заголовка (номер, название,
время), каждый шаг отмечается ✔ или ✖ со временем выполнения. Результаты
утилит и скриптов показываются компактными таблицами. Для слайдов достаточно
скриншотов этих таблиц.

- `logs/<время>_<этап>.log` — вывод этапа целиком;
- `logs/raw/<время>_<этап>_NN.log` — полный вывод каждой команды;
- `VERBOSE=1 ./migrate_all.sh <этап>` — показывать полный вывод в терминале.

## Структура репозитория

```text
generator/spec.py              единая модель: 41 таблица, виды значений, имена в каждой СУБД
generator/generate.py          синтетические данные -> data/oracle, data/mysql, data/mssql
source/oracle|mysql|mssql/     01_schema.sql — схема источника, 02_code.sql — хранимый код
target/postgresql/             00_database, 01_migr_utils, 02_schema, 03_code, 90_smoke_tests
migration/oracle/              ora2pg.conf, run_ora2pg.sh, 10_precheck.sql
migration/mysql/               pgloader.load, run_pgloader.sh, 20_stage_to_target.sql, 10_precheck.sql
migration/mssql/               pgloader.load, run_pgloader.sh, freetds.conf, 20_stage_to_target.sql, 10_precheck.sql
migration/common/stage_sql.py  генератор 20_stage_to_target.sql (staging -> kipia)
migration/common/pretty.py     компактные таблицы-сводки для терминала
migration/uniload.py           единый загрузчик для всех источников
validation/validate.py         сверка источник -> цель и трёх целей между собой
validation/bench.py            разбор журналов и сводка замеров
docs/RUN.md                    пошаговая инструкция по запуску
docs/normalization.md          краткое описание нормализации и её проверки
docs/audit.md                  журнал аудита: что удалено, исправлено, оставлено
docs/manual/pdf/               методические пособия (PDF)
docs/manual/src/               исходники пособий (HTML)
docs/manual/build.ps1          пересборка PDF через headless Chrome
```

## Ключевые решения

- **Нормализация.** Во всех источниках и в цели — те же отношения и
  потенциальные ключи. `validate.py keys` сравнивает ключи по каталогам СУБД
  (а не по тексту DDL), `validate.py cross` — данные трёх целевых баз.
- **Что утилиты не переносят сами.** Категории запчастей (hierarchyid в MS SQL,
  путь `/1/2/` в Oracle → `ltree`) — 16 строк переносит единый загрузчик.
  В MS SQL он же переносит `facility` из-за потери точности `decimal(9,6)` в
  pgloader. Триггеры, процедуры и представления переносятся вручную
  (`target/postgresql/03_code.sql`).
- **MySQL и pgloader 3.6.** Нужны `mysql_native_password` (задано в
  `docker-compose.yml`) и `character_set_results = 'utf8mb3'` в `pgloader.load`,
  иначе pgloader падает на коллациях MySQL 8 с номером > 254.
- **MySQL не умеет отключать триггеры**, поэтому его код создаётся после
  загрузки данных. Секционированная таблица в MySQL не может иметь FK, поэтому
  `measurement` там не секционирована.
- Если штатная утилита завершилась ошибкой, этап `data` переносит данные единым
  загрузчиком и отмечает строку утилиты в `logs/bench.csv` как `FAIL`.

## Проверено

Полный цикл прогнан 10.12.2026 на этом стенде (Windows 11 + Docker Desktop +
WSL2) для всех трёх источников: **149 696 строк**, из них `measurement` —
**101 920**. Oracle 23ai, MySQL 8.0, SQL Server 2022; PostgreSQL 18.7;
pgloader 3.6.10; ora2pg 25.0.

Результат: counts 41/41, checksums 41/41, keys 41/41 (76 ключей), cross 41/41,
0 «висячих» ссылок по 46 FK, 35/35 дымовых тестов в каждой базе.

Ключевые времена: загрузка в источники — 33,8 / 3,9 / 5,9 с
(Oracle / MySQL / MS SQL); перенос штатной утилитой — 78,6 / 3,4 / 5,7 с;
единый загрузчик — 3,3 / 5,4 / 5,1 с. Подробности — в `report/bench.md`.

## Методические пособия

PDF-пособия в `docs/manual/pdf/`:

1. `01_Обзор_проекта.pdf` — цель, архитектура, модель данных, этапы.
2. `02_Структура_репозитория.pdf` — разбор файлов и потока выполнения.
3. `03_Миграция_Oracle_ora2pg.pdf` — Oracle, ora2pg, PL/SQL → PL/pgSQL.
4. `04_Миграция_MySQL_pgloader.pdf` — MySQL, pgloader, staging → kipia.
5. `05_Миграция_MSSQL_pgloader.pdf` — SQL Server, FreeTDS, hierarchyid.
6. `06_Целевая_схема_PostgreSQL.pdf` — DDL, типы, ограничения, код, тесты.
7. `07_Валидация_и_замеры.pdf` — методика сверки и бенчмарка.
8. `08_Защита_вопросы_и_ответы.pdf` — вопросы преподавателя и ответы.

## История изменений

- `docs/manual/pdf/` — пособия добавлены при подготовке к защите.
- Удалён неиспользуемый `validation/vendor/mermaid.min.js` (3,5 МБ).
- Исправлены устаревшие упоминания MySQL 8.4 (стенд использует MySQL 8.0).
- Удалена неиспользуемая функция `migr.insert_from_text_stage` и мёртвая ветка
  `stage_sql.py`; исправлен отчёт `bench.py`.
