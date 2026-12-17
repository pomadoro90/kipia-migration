# Как запустить проект

Пошаговая инструкция: от установки Docker до полного цикла миграции и
просмотра результатов.

## 1. Что нужно

- Windows 10/11 x64 (или Linux/macOS с Docker Engine и Docker Compose v2).
- Docker Desktop с движком **Linux containers**.
- Git for Windows (в комплекте есть Git Bash) — для `migrate_all.sh`.
- 16 ГБ оперативной памяти (минимум 8–10 ГБ; Oracle и SQL Server тяжёлые).
- Около 20–30 ГБ свободного диска под образы, данные и журналы.
- Доступ в интернет для первой загрузки образов и пакетов.

На Windows 11 Home Docker Desktop работает через **WSL2**. Если WSL2 ещё не
установлен, включите компоненты и перезагрузитесь:

```powershell
wsl --install --no-distribution
```

Если команда ругается на отсутствие компонентов, включите их явно (от имени
администратора) и перезагрузите Windows:

```powershell
dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart
dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart
```

После перезагрузки установите Docker Desktop (backend WSL 2) или с официального
сайта: <https://www.docker.com/products/docker-desktop/>.

Проверьте, что движок работает:

```powershell
docker info
docker compose version
```

Если Docker не стартует, откройте Docker Desktop и дождитесь статуса
`Engine running`, затем повторите `docker info`.

### Память для WSL2

По умолчанию Docker может забрать не весь доступный объём. Для стенда удобно
ограничить потребление в `C:\Users\<пользователь>\.wslconfig`:

```ini
[wsl2]
memory=9GB
processors=4
swap=4GB
localhostForwarding=true
```

После изменения файла выполните `wsl --shutdown` и заново запустите Docker
Desktop.

## 2. Получить проект

```bash
git clone https://github.com/pomadoro90/kipia-migration.git
cd kipia-migration
```

Или перейдите в уже распакованный каталог:

```powershell
cd C:\storage\kipia-migration\kipia-migration
```

Все команды `./migrate_all.sh` выполняются из **корня проекта** через Git Bash.
В PowerShell можно открыть Git Bash или вызвать его так:

```powershell
& "C:\Program Files\Git\bin\bash.exe" -c "cd /c/storage/kipia-migration/kipia-migration && ./migrate_all.sh"
```

## 3. Первый запуск стенда

Сначала собирается контейнер инструментов (`ora2pg`, `pgloader`, `psql`,
Python-драйверы) и поднимаются четыре СУБД:

```bash
docker compose up -d --build --wait
```

Первый запуск занимает **10–20 минут**: скачиваются образы Oracle Free,
SQL Server 2022, MySQL 8.0, PostgreSQL 18, ставятся пакеты и Oracle Instant
Client. Повторный запуск — секунды.

Проверить состояние:

```powershell
docker compose ps
```

Все пять сервисов должны быть `Up`/`healthy`: `oracle`, `mysql`, `mssql`,
`postgres`, `tools`.

## 4. Выбрать объём данных

Объём задаётся шагом телеметрии `MEAS_MINUTES`:

| `MEAS_MINUTES` | Строк в `measurement` | Всего строк | Когда использовать |
|---:|---:|---:|---|
| `2400` | ~101 920 | ~149 696 | быстрый прогон, проверка кода |
| `240` | ~1 019 200 | ~1 067 000 | средний объём |
| `24` (по умолчанию) | ~10 000 000 | ~10 060 000 | полный замер |

Для первого запуска рекомендуется `2400`.

## 5. Полный цикл

В Git Bash из корня проекта:

```bash
MEAS_MINUTES=2400 ./migrate_all.sh
```

Скрипт выполняет этапы по порядку:

1. `gen` — генерация данных в трёх форматах;
2. `sources` — схема, код и загрузка в Oracle, MySQL, MS SQL;
3. `precheck` — предмиграционные проверки;
4. `assess` — оценка и черновой экспорт ora2pg;
5. `target` — создание трёх баз PostgreSQL и схемы `kipia`;
6. `data` — перенос штатными утилитами (ora2pg, pgloader);
7. `link` — identity, материализованное представление, ANALYZE, проверка FK;
8. `validate` — counts, checksums, keys и cross-сравнение;
9. `tests` — дымовые тесты кода;
10. `bench` — перенос единым загрузчиком;
11. `report` — сводка в `report/bench.md`.

Всё время выполнения на 149 696 строках — около 8 минут (без первого
скачивания образов). В терминале будут заголовки этапов, ✔/✖ и таблицы.

## 6. Запуск по частям

Можно повторять отдельные этапы и ограничивать их одним источником
(`oracle`, `mysql`, `mssql`):

```bash
./migrate_all.sh gen
./migrate_all.sh precheck mysql
./migrate_all.sh target mysql
./migrate_all.sh data mysql
./migrate_all.sh link mysql
./migrate_all.sh validate mysql
./migrate_all.sh tests mysql
./migrate_all.sh report
```

Пример: пересобрать только MySQL-маршрут после правки кода.

## 7. Где смотреть результаты

| Что | Где |
|---|---|
| Сводка скорости | `report/bench.md` |
| Сырые замеры | `logs/bench.csv`, `logs/bench_tables.csv` |
| Отчёты сверки | `validation/report_<источник>.md`, `validation/report_cross.md` |
| Полные журналы команд | `logs/raw/` |
| Журнал этапа | `logs/<время>_<этап>.log` |
| Черновики ora2pg | `migration/oracle/out/`, `migration/oracle/reports/` |
| Журналы pgloader | `migration/mysql/out/`, `migration/mssql/out/` |

Ожидаемый результат корректного прогона:

```text
counts:    41 / 41
checksums: 41 / 41
keys:      41 / 41 (76 ключей)
cross:     41 / 41
FK orphans: 0 по 46 FK
smoke tests: 35 / 35 в каждой базе
```

## 8. Остановить или перезапустить

Остановить контейнеры, сохранив их состояние:

```bash
docker compose stop
```

Запустить снова:

```bash
docker compose start
```

Полностью удалить контейнеры (данные в СУБД при этом пропадут, файлы на хосте
в `data/` останутся):

```bash
docker compose down
```

Чистый повторный запуск с нуля:

```bash
docker compose down
rm -rf data logs report \
  migration/oracle/out migration/oracle/reports \
  migration/mysql/out migration/mssql/out \
  validation/report_*.md
docker compose up -d --build --wait
MEAS_MINUTES=2400 ./migrate_all.sh
```

## 9. Частые проблемы

| Симптом | Что делать |
|---|---|
| `Cannot connect to the Docker daemon` | Запустить Docker Desktop, дождаться `Engine running`, проверить `docker info` |
| WSL2 не стартует после установки | Перезагрузить Windows; проверить `.wslconfig`; `wsl --shutdown` |
| `docker compose up` падает на портах | Заняты 5432/3306/1433/1521 — остановить локальные СУБД или изменить порты в `docker-compose.yml` |
| Oracle долго не `healthy` | Первый старт Oracle занимает 2–15 минут; смотреть `docker compose logs -f oracle` |
| Не собирается `tools` на Oracle Instant Client | Проверить доступ к `download.oracle.com`; повторить `docker compose build tools` |
| `permission denied: ./migrate_all.sh` | Выполнить `chmod +x migrate_all.sh` |
| Не хватает памяти | Использовать `MEAS_MINUTES=2400`, закрыть лишние приложения, проверить `.wslconfig` |
| pgloader завершился ошибкой | Смотреть `migration/mysql/out/pgloader.log` или `migration/mssql/out/pgloader.log`; этап `data` автоматически попробует `uniload.py` |
| Нужен полный вывод команды | `VERBOSE=1 ./migrate_all.sh <этап>` |

## 10. Быстрый сценарий для этого компьютера

Docker Desktop и WSL2 уже установлены, проект лежит в
`C:\storage\kipia-migration\kipia-migration`. Если контейнеры остановлены:

```powershell
# 1. Запустить Docker Desktop (если ещё не запущен)
Start-Process "C:\Program Files\Docker\Docker\Docker Desktop.exe"

# 2. Дождаться движка
docker info

# 3. Поднять стенд
cd C:\storage\kipia-migration\kipia-migration
docker compose up -d --build --wait

# 4. Запустить миграцию на ~100 тыс. строк
& "C:\Program Files\Git\bin\bash.exe" -c "cd /c/storage/kipia-migration/kipia-migration && MEAS_MINUTES=2400 ./migrate_all.sh"
```

После завершения открыть `report/bench.md` и `validation/report_*.md`.
