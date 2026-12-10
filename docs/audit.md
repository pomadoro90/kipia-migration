# Аудит кодовой базы перед защитой

Документ фиксирует, что было проверено, что изменено и почему. Он не заменяет
методические пособия, а служит «журналом работ» и ответом на вопрос «что здесь
лишнее».

## 1. Что проверено

- Все 41 таблица сопоставлены между `generator/spec.py`, тремя исходными
  схемами и целевой схемой.
- Прослежены все этапы `migrate_all.sh`: от генерации данных до отчёта.
- Проверены конфигурации ora2pg и pgloader, включая переменные окружения,
  приведение типов и ограничения версий.
- Проверены все Python-модули на согласованность с `spec.py` и на отсутствие
  мёртвых веток.
- Проверены SQL-файлы на устаревшие имена, битые ссылки и комментарии,
  противоречащие фактической схеме.
- Проверено, что сгенерированные `20_stage_to_target.sql` соответствуют
  `stage_sql.py` (для MSSQL две таблицы сознательно пропущены).

## 2. Что удалено

| Объект | Размер / объём | Причина |
|---|---|---|
| `validation/vendor/mermaid.min.js` | 3,5 МБ | ни один файл проекта не ссылается на Mermaid |
| `validation/vendor/mermaid.LICENSE` | 1 КБ | лицензия удалённой библиотеки |
| `migr.insert_from_text_stage()` | ~45 строк | не вызывается ни из SQL, ни из Python |
| ветка `vpartcategoryexport` в `stage_sql.py` | ~4 строки | таблица пропускается и переносится `uniload.py` |
| устаревший `docs/normalization.md` | 123 строки | переписан: были имена `ASSETS`, `KipiaHR`, файл `06_cross_system_fk.sql` |

## 3. Что исправлено

| Файл | Исправление |
|---|---|
| `source/mysql/01_schema.sql` | MySQL 8.4 → 8.0; уточнено объяснение `mysql_native_password` |
| `migration/oracle/ora2pg.conf` | `PG_VERSION` 17 с пояснением, что для `COPY` версия не важна |
| `validation/bench.py` | убрано запутанное выражение `if False else` при формировании Markdown |
| `target/postgresql/90_smoke_tests.sql` | `hr_stock` → «персонал и склад» |
| `README.md` | структура, ссылки на пособия, история изменений, единая версия MySQL |
| `docs/normalization.md` | переписан под фактические 41 таблицу и правила проекта |
| `migration/common/stage_sql.py` | упрощены `select_from_stage` и `stage_table`, уточнён комментарий |

## 4. Что оставлено сознательно

- **Комментарии «МИГР:»** в `target/postgresql/02_schema.sql` и `03_code.sql`.
  Они объясняют, почему тип или ограничение заменены. Это материал для защиты,
  а не шум.
- **Сгенерированные `20_stage_to_target.sql`.** Они нужны во время выполнения;
  в шапке указано, что редактировать вручную нельзя.
- **`source/oracle/04_post_load.sql`.** Вызывается из сгенерированного
  `data/oracle/load.sh`.
- **`migration/common/pretty.py`.** Парсеры журналов используются в
  `migrate_all.sh` для сводок.
- **`docs/manual/src/*.html`.** Исходники PDF; их удобно править и
  пересобирать.

## 5. Карта файлов

| Файл | Роль |
|---|---|
| `generator/spec.py` | единая модель: 41 таблица, виды значений, имена |
| `generator/generate.py` | данные, форматы, скрипты загрузки |
| `source/oracle/01_schema.sql` | схема Oracle, секции, LOB, PL/SQL-объекты |
| `source/oracle/02_code.sql` | пакет, триггеры, представления, MV, синоним |
| `source/mysql/01_schema.sql` | схема MySQL, AUTO_INCREMENT, JSON, TIME |
| `source/mysql/02_code.sql` | триггеры, процедуры, представления |
| `source/mssql/01_schema.sql` | схема SQL Server, hierarchyid, секции |
| `source/mssql/02_code.sql` | T-SQL: триггеры, схема `maint`, MERGE |
| `target/postgresql/00_database.sql` | база, расширения, ICU-коллация |
| `target/postgresql/01_migr_utils.sql` | служебные функции миграции |
| `target/postgresql/02_schema.sql` | 41 таблица, ограничения, индексы |
| `target/postgresql/03_code.sql` | триггеры, пакет, представления, MV |
| `target/postgresql/90_smoke_tests.sql` | 35 дымовых тестов |
| `migration/oracle/*` | ora2pg, precheck, запуск |
| `migration/mysql/*` | pgloader, staging-SQL, precheck |
| `migration/mssql/*` | pgloader, FreeTDS, staging-SQL, precheck |
| `migration/uniload.py` | единый загрузчик SELECT → COPY |
| `migration/common/stage_sql.py` | генератор staging → kipia |
| `migration/common/pretty.py` | таблицы-сводки для терминала |
| `validation/validate.py` | counts, checksums, keys, cross |
| `validation/bench.py` | разбор журналов и `report/bench.md` |
| `migrate_all.sh` | оркестратор этапов |
| `docker-compose.yml` | пять контейнеров стенда |
| `migration/Dockerfile` | ora2pg, pgloader, psql, Python-драйверы |

## 6. Риски и что проверить на стенде

1. **Oracle-ветка** требует ресурсов и первого запуска: Instant Client,
   DBD::Oracle, `sqlldr`, права `SELECT_CATALOG_ROLE`. На этом стенде ветка
   прогнана 10.12.2026 успешно.
2. **MS SQL-ветка** чувствительна к FreeTDS: без `client charset = UTF-8`
   кириллица теряется.
3. **pgloader 3.6** требует `mysql_native_password` и `utf8mb3`; на другой
   версии MySQL поведение может отличаться.
4. **`PG_VERSION 17`** в ora2pg — консервативно; на `COPY` не влияет, но при
   генерации DDL для PostgreSQL 18 часть возможностей не будет использована.
5. **Ресурсы Docker**: Oracle и SQL Server требуют памяти; на слабой машине
   возможны таймауты healthcheck.

## 7. Рекомендации на будущее

- Вынести пароли из `docker-compose.yml` в `.env` (файл уже в `.gitignore`).
- Добавить повторные прогоны бенчмарка и доверительные интервалы.
- Для больших объёмов — `UNLOGGED` staging и параллельный `COPY`.
- Добавить CI-проверку `python -m py_compile` и `bash -n` для скриптов.
- Для продакшена — отдельные роли, резервное копирование и мониторинг.
