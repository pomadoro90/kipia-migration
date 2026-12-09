/* =====================================================================
   Предмиграционные проверки на стороне MS SQL (база Kipia).
   Каждая строка — решение в целевой схеме и факт, который его обосновывает.
   Ожидается 0 во всех строках.
   Запуск: sqlcmd -S localhost -U sa -P <пароль> -C -I -d Kipia -i 10_precheck.sql
   ===================================================================== */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SELECT N'datetime2(7): дробные секунды (в PG максимум 6 знаков)' AS check_name,
       (SELECT COUNT(*) FROM dbo.Stock WHERE DATEPART(nanosecond, UpdatedAt) % 1000 <> 0) AS violations
UNION ALL
SELECT N'Коды допусков не в верхнем регистре (CHECK upper() в PG)',
       (SELECT COUNT(*) FROM dbo.Qualification
         WHERE QualificationCode COLLATE Cyrillic_General_CS_AS <> UPPER(QualificationCode))
UNION ALL
SELECT N'Наименования с хвостовыми пробелами (MS SQL их игнорирует при сравнении, PG — нет)',
       (SELECT COUNT(*) FROM dbo.Position WHERE DATALENGTH(PositionName) <> DATALENGTH(RTRIM(PositionName)))
     + (SELECT COUNT(*) FROM dbo.SparePart WHERE DATALENGTH(PartNo) <> DATALENGTH(RTRIM(PartNo)))
     + (SELECT COUNT(*) FROM dbo.OrgUnit WHERE DATALENGTH(UnitName) <> DATALENGTH(RTRIM(UnitName)))
UNION ALL
SELECT N'Пустые строки '''' (в PG останутся пустыми, не NULL)',
       (SELECT COUNT(*) FROM dbo.Employee WHERE MiddleName = N'' OR Email = '')
UNION ALL
SELECT N'JSON: невалидные документы (jsonb не примет)',
       (SELECT COUNT(*) FROM dbo.SparePart WHERE Specs IS NOT NULL AND ISJSON(Specs) = 0)
     + (SELECT COUNT(*) FROM dbo.EquipmentModel WHERE SpecJson IS NOT NULL AND ISJSON(SpecJson) = 0)
UNION ALL
SELECT N'Отсутствия пересекаются (EXCLUDE в PG не даст загрузить)',
       (SELECT COUNT(*) FROM dbo.EmployeeAbsence a JOIN dbo.EmployeeAbsence b
          ON a.EmployeeId = b.EmployeeId AND a.AbsenceId < b.AbsenceId
         AND a.StartsAt < b.EndsAt AND b.StartsAt < a.EndsAt)
UNION ALL
SELECT N'hierarchyid с дробными метками /1.5/ (ltree их не выразит)',
       (SELECT COUNT(*) FROM dbo.PartCategory WHERE CategoryNode.ToString() LIKE '%.%')
UNION ALL
SELECT N'Плановая длительность наряда не кратна минуте/неположительна',
       (SELECT COUNT(*) FROM dbo.MaintOrder WHERE PlannedDuration <= 0)
UNION ALL
SELECT N'Измерения за пределами секций PG 2025-2027 (попадут в DEFAULT)',
       (SELECT COUNT(*) FROM dbo.Measurement WHERE MeasuredAt < '2025-01-01' OR MeasuredAt >= '2028-01-01')
UNION ALL
SELECT N'Недоверенные ограничения (is_not_trusted = 1)',
       (SELECT COUNT(*) FROM sys.foreign_keys WHERE is_not_trusted = 1)
     + (SELECT COUNT(*) FROM sys.check_constraints WHERE is_not_trusted = 1);

-- Смещения часовых поясов в datetimeoffset: в timestamptz сохранится момент, но не смещение
SELECT CAST(N'datetimeoffset: различные смещения' AS nvarchar(40)) AS info,
       CAST(STRING_AGG(o, ', ') AS nvarchar(40)) AS tz_list
  FROM (SELECT DISTINCT DATENAME(tzoffset, OrderedAt) AS o FROM dbo.PurchaseOrder) x;

-- Инвентаризация для отчёта
SELECT type_desc, COUNT(*) AS n
  FROM sys.objects
 WHERE is_ms_shipped = 0
 GROUP BY type_desc
 ORDER BY type_desc;
