# Методические пособия

PDF-пособия для подготовки к защите. Исходники — HTML в `src/`, общий стиль —
`src/style.css`, готовые файлы — в `pdf/`.

| Файл | О чём |
|---|---|
| `pdf/01_Обзор_проекта.pdf` | цель, архитектура стенда, модель, маршруты, критерии успеха |
| `pdf/02_Структура_репозитория.pdf` | разбор файлов и потока выполнения, что удалено |
| `pdf/03_Миграция_Oracle_ora2pg.pdf` | Oracle, ora2pg, PL/SQL → PL/pgSQL, ловушки |
| `pdf/04_Миграция_MySQL_pgloader.pdf` | MySQL 8.0, pgloader, staging, pgloader 3.6 |
| `pdf/05_Миграция_MSSQL_pgloader.pdf` | SQL Server, FreeTDS, hierarchyid, decimal |
| `pdf/06_Целевая_схема_PostgreSQL.pdf` | DDL, типы, ограничения, код, тесты |
| `pdf/07_Валидация_и_замеры.pdf` | методика сверки и бенчмарка, ограничения |
| `pdf/08_Защита_вопросы_и_ответы.pdf` | 60 вопросов, сценарий демо, чек-лист |

## Пересборка

Нужен установленный Google Chrome. Из корня проекта:

```powershell
powershell -ExecutionPolicy Bypass -File docs/manual/build.ps1
```

Скрипт печатает все `src/*.html` в `pdf/*.pdf` без колонтитулов Chrome.
Если Chrome установлен в нестандартное место, передайте путь:

```powershell
powershell -ExecutionPolicy Bypass -File docs/manual/build.ps1 `
  -Chrome "C:\Program Files\Google\Chrome\Application\chrome.exe"
```

## Как править

- Текст и структура — в соответствующем HTML-файле.
- Стили — в `src/style.css`; размеры страницы A4, поля 17/15/19/15 мм.
- Не добавляйте колонтитулы в HTML: PDF печатается с
  `--no-pdf-header-footer`.
- После правки пересоберите PDF и проверьте, что таблицы и блоки кода не
  разрываются неудачно.
