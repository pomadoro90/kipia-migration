/* =====================================================================
   Источник: MS SQL Server — хранимый код базы Kipia (T-SQL)
   Тот же набор правил и операций, что в Oracle и MySQL, средствами T-SQL:
     триггеры уровня оператора с псевдотаблицами inserted/deleted,
     курсор в триггере тревог, схема maint вместо пакета, SESSION_CONTEXT
     вместо переменной пакета, OPENJSON вместо коллекции, MERGE ... OUTPUT,
     TRY/CATCH + THROW, OUTPUT INTO для GUID, рекурсивный CTE, STRING_AGG,
     OUTER APPLY, TOP, hierarchyid, синоним.
   Запуск: sqlcmd -S localhost -U sa -P <пароль> -C -I -d Kipia -i 02_code.sql
   ===================================================================== */
USE Kipia;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
GO
IF SCHEMA_ID(N'maint') IS NULL EXEC (N'CREATE SCHEMA maint');   -- аналог пакета PKG_MAINTENANCE
GO

/* =====================================================================
   Часть I. Оборудование и измерения
   ===================================================================== */
/* 1. Согласованность подтипов: триггер уровня оператора проверяет все строки inserted */
CREATE OR ALTER TRIGGER dbo.trg_Sensor_Subtype
ON dbo.Sensor
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM inserted i
                WHERE NOT EXISTS (SELECT 1 FROM dbo.Equipment e
                                    JOIN dbo.SensorModel sm ON sm.ModelId = e.ModelId
                                   WHERE e.EquipmentId = i.EquipmentId))
        THROW 51010, N'Оборудование не является средством измерения', 1;
END;
GO

CREATE OR ALTER TRIGGER dbo.trg_Valve_Subtype
ON dbo.Valve
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM inserted i
                WHERE NOT EXISTS (SELECT 1 FROM dbo.Equipment e
                                    JOIN dbo.ValveModel vm ON vm.ModelId = e.ModelId
                                   WHERE e.EquipmentId = i.EquipmentId))
        THROW 51011, N'Оборудование не является арматурой', 1;
END;
GO

/* 2. Тревоги по уставкам. Триггер T-SQL срабатывает один раз на оператор,
      а алгоритм последовательный (каждое показание зависит от предыдущей
      открытой тревоги) — строки inserted обходятся курсором по времени. */
CREATE OR ALTER TRIGGER dbo.trg_Measurement_Alarm
ON dbo.Measurement
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @sid int, @at datetime2(0), @v float, @low float, @high float,
            @kind char(2), @openKind char(2), @openAt datetime2(0);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.SensorId, i.MeasuredAt, i.MeasValue, s.SetpointLow, s.SetpointHigh
          FROM inserted i
          JOIN dbo.Sensor s ON s.EquipmentId = i.SensorId
         ORDER BY i.SensorId, i.MeasuredAt;
    OPEN c;
    FETCH NEXT FROM c INTO @sid, @at, @v, @low, @high;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @kind = CASE WHEN @low  IS NOT NULL AND @v < @low  THEN 'LO'
                         WHEN @high IS NOT NULL AND @v > @high THEN 'HI' END;
        SELECT @openKind = NULL, @openAt = NULL;
        SELECT TOP (1) @openKind = AlarmKind, @openAt = RaisedAt
          FROM dbo.AlarmEvent
         WHERE SensorId = @sid AND ClearedAt IS NULL;

        IF @openKind IS NOT NULL AND (@kind IS NULL OR @kind <> @openKind)
            UPDATE dbo.AlarmEvent SET ClearedAt = @at WHERE SensorId = @sid AND RaisedAt = @openAt;

        IF @kind IS NOT NULL AND (@openKind IS NULL OR @kind <> @openKind)
            INSERT INTO dbo.AlarmEvent (SensorId, RaisedAt, AlarmKind) VALUES (@sid, @at, @kind);

        FETCH NEXT FROM c INTO @sid, @at, @v, @low, @high;
    END;
    CLOSE c;
    DEALLOCATE c;
END;
GO

/* 3. Обслуживание: схема maint вместо пакета */
CREATE OR ALTER PROCEDURE maint.LogError
    @Source  nvarchar(128),
    @Message nvarchar(4000)
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO dbo.ErrorLog (SourceName, Message) VALUES (LEFT(@Source, 128), LEFT(@Message, 4000));
END;
GO

-- Работы передаются JSON-массивом строк (N'["Осмотр","Смазка"]')
CREATE OR ALTER PROCEDURE maint.CreateOrder
    @EquipmentId   int,
    @MaintType     varchar(4),
    @PlannedStart  datetime2(0),
    @DurationHours int,
    @Tasks         nvarchar(max) = NULL,
    @OrderId       int OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        INSERT INTO dbo.MaintOrder (OrderNo, EquipmentId, MaintTypeCode, PlannedStart, PlannedDuration)
        VALUES (CONCAT('TMP-', LEFT(REPLACE(CONVERT(varchar(36), NEWID()), '-', ''), 16)),
                @EquipmentId, @MaintType, @PlannedStart, @DurationHours * 60);
        SET @OrderId = SCOPE_IDENTITY();

        UPDATE dbo.MaintOrder
           SET OrderNo = CONCAT(@MaintType, '-', YEAR(@PlannedStart), '-', RIGHT(CONCAT('000000', @OrderId), 6))
         WHERE OrderId = @OrderId;

        IF @Tasks IS NOT NULL
            INSERT INTO dbo.MaintTask (OrderId, [LineNo], TaskText)
            SELECT @OrderId, CAST([key] AS int) + 1, [value]
              FROM OPENJSON(@Tasks);

        COMMIT TRANSACTION;
        -- «переменная пакета» живёт в контексте сеанса
        EXEC sys.sp_set_session_context @key = N'last_order_id', @value = @OrderId;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        DECLARE @msg nvarchar(4000) = ERROR_MESSAGE();
        EXEC maint.LogError N'maint.CreateOrder', @msg;   -- после отката: запись журнала сохранится
        THROW;
    END CATCH
END;
GO

CREATE OR ALTER FUNCTION maint.LastOrderId ()
RETURNS int
AS
BEGIN
    RETURN CAST(SESSION_CONTEXT(N'last_order_id') AS int);
END;
GO

CREATE OR ALTER PROCEDURE maint.StartOrder
    @OrderId int,
    @At      datetimeoffset(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.MaintOrder
       SET OrderStatus = 'IN_WORK', ActualStart = COALESCE(@At, SYSDATETIMEOFFSET())
     WHERE OrderId = @OrderId AND OrderStatus = 'PLANNED';
    IF @@ROWCOUNT = 0
        THROW 51001, N'Наряд не найден или уже начат', 1;
END;
GO

CREATE OR ALTER PROCEDURE maint.CompleteTask
    @OrderId int,
    @LineNo  int
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.MaintTask SET DoneFlag = 1 WHERE OrderId = @OrderId AND [LineNo] = @LineNo;
    IF @@ROWCOUNT = 0
        THROW 51004, N'Работа не найдена', 1;
END;
GO

CREATE OR ALTER PROCEDURE maint.CloseOrder
    @OrderId int,
    @At      datetimeoffset(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @open int, @msg nvarchar(4000);
    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @open = COUNT(*) FROM dbo.MaintTask WHERE OrderId = @OrderId AND DoneFlag = 0;
        IF @open > 0
        BEGIN
            SET @msg = CONCAT(N'В наряде ', @OrderId, N' не выполнено работ: ', @open);
            THROW 51002, @msg, 1;
        END;
        UPDATE dbo.MaintOrder
           SET OrderStatus = 'DONE', ActualEnd = COALESCE(@At, SYSDATETIMEOFFSET())
         WHERE OrderId = @OrderId AND OrderStatus = 'IN_WORK';
        IF @@ROWCOUNT = 0
            THROW 51003, N'Наряд не в работе', 1;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SET @msg = ERROR_MESSAGE();
        EXEC maint.LogError N'maint.CloseOrder', @msg;
        THROW;
    END CATCH
END;
GO

-- Вставить новый статус или исправить статус с тем же моментом начала
CREATE OR ALTER PROCEDURE maint.SetStatus
    @EquipmentId int,
    @Status      varchar(16),
    @From        datetime2(0) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @From = COALESCE(@From, CAST(SYSDATETIME() AS datetime2(0)));
    MERGE dbo.EquipStatusHist AS h
    USING (SELECT @EquipmentId AS EquipmentId, @From AS ValidFrom, @Status AS StatusCode) AS s
       ON h.EquipmentId = s.EquipmentId AND h.ValidFrom = s.ValidFrom
    WHEN MATCHED THEN UPDATE SET StatusCode = s.StatusCode
    WHEN NOT MATCHED THEN INSERT (EquipmentId, ValidFrom, StatusCode) VALUES (s.EquipmentId, s.ValidFrom, s.StatusCode);
END;
GO

-- Производная величина: не хранится, а вычисляется
CREATE OR ALTER FUNCTION maint.NextCalibrationDate (@SensorId int)
RETURNS date
AS
BEGIN
    DECLARE @due date;
    SELECT @due = DATEADD(month, sm.CalibIntervalMonths,
                          COALESCE((SELECT MAX(c.CalibratedOn) FROM dbo.Calibration c
                                     WHERE c.SensorId = s.EquipmentId AND c.Result = 'P'), e.InstalledOn))
      FROM dbo.Sensor s
      JOIN dbo.Equipment e     ON e.EquipmentId = s.EquipmentId
      JOIN dbo.SensorModel sm  ON sm.ModelId = e.ModelId
     WHERE s.EquipmentId = @SensorId;
    RETURN @due;
END;
GO

CREATE OR ALTER FUNCTION maint.SensorHealth (@SensorId int, @From datetime2(0), @To datetime2(0))
RETURNS decimal(5,2)
AS
BEGIN
    RETURN (SELECT CAST(ROUND(100.0 * SUM(CASE WHEN Quality = 'G' THEN 1 ELSE 0 END) / NULLIF(COUNT(*), 0), 2) AS decimal(5,2))
              FROM dbo.Measurement
             WHERE SensorId = @SensorId AND MeasuredAt >= @From AND MeasuredAt < @To);
END;
GO

/* 4. Представления оборудования */
-- Иерархия подразделений: рекурсивный CTE (ORDER BY в представлении недопустим)
CREATE OR ALTER VIEW dbo.vOrgTree
AS
WITH t AS (
    SELECT OrgUnitId, ParentId, UnitCode, UnitName, 1 AS Depth,
           CAST(N'/' + UnitCode AS nvarchar(1000)) AS Path, UnitCode AS RootCode
      FROM dbo.OrgUnit
     WHERE ParentId IS NULL
    UNION ALL
    SELECT c.OrgUnitId, c.ParentId, c.UnitCode, c.UnitName, t.Depth + 1,
           CAST(t.Path + N'/' + c.UnitCode AS nvarchar(1000)), t.RootCode
      FROM dbo.OrgUnit c
      JOIN t ON c.ParentId = t.OrgUnitId
)
SELECT OrgUnitId, ParentId, UnitCode, UnitName, Depth, Path, RootCode,
       CASE WHEN EXISTS (SELECT 1 FROM dbo.OrgUnit x WHERE x.ParentId = t.OrgUnitId) THEN 0 ELSE 1 END AS IsLeaf
  FROM t;
GO

-- Текущий статус: последняя запись истории
CREATE OR ALTER VIEW dbo.vEquipmentCurrent
AS
SELECT e.EquipmentId, e.SerialNo, m.ModelName, mf.ManufacturerName, t.TypeName, f.FacilityCode,
       h.StatusCode AS CurrentStatus, h.ValidFrom AS StatusSince
  FROM dbo.Equipment e
  JOIN dbo.EquipmentModel m ON m.ModelId = e.ModelId
  JOIN dbo.Manufacturer mf  ON mf.ManufacturerId = m.ManufacturerId
  JOIN dbo.EquipmentType t  ON t.EquipmentTypeId = m.EquipmentTypeId
  JOIN dbo.Facility f       ON f.FacilityId = e.FacilityId
  OUTER APPLY (SELECT TOP (1) x.StatusCode, x.ValidFrom
                 FROM dbo.EquipStatusHist x
                WHERE x.EquipmentId = e.EquipmentId
                ORDER BY x.ValidFrom DESC) h;
GO

CREATE OR ALTER VIEW dbo.vCalibrationDue
AS
SELECT s.EquipmentId AS SensorId, s.Tag, sm.CalibIntervalMonths, lc.LastCalibratedOn,
       nd.NextDueOn,
       CASE SIGN(DATEDIFF(day, CAST(GETDATE() AS date), nd.NextDueOn))
            WHEN -1 THEN 'OVERDUE' WHEN 0 THEN 'TODAY' ELSE 'OK' END AS DueState
  FROM dbo.Sensor s
  JOIN dbo.Equipment e    ON e.EquipmentId = s.EquipmentId
  JOIN dbo.SensorModel sm ON sm.ModelId = e.ModelId
  OUTER APPLY (SELECT MAX(c.CalibratedOn) AS LastCalibratedOn
                 FROM dbo.Calibration c
                WHERE c.SensorId = s.EquipmentId AND c.Result = 'P') lc
  CROSS APPLY (SELECT DATEADD(month, sm.CalibIntervalMonths, COALESCE(lc.LastCalibratedOn, e.InstalledOn)) AS NextDueOn) nd;
GO

-- Суточная статистика. Индексированное (материализованное) представление
-- здесь невозможно: оно не допускает MIN/MAX/AVG — обычное представление.
CREATE OR ALTER VIEW dbo.vSensorDaily
AS
SELECT SensorId, CAST(MeasuredAt AS date) AS MeasDay, COUNT_BIG(*) AS N,
       MIN(MeasValue) AS VMin, MAX(MeasValue) AS VMax, AVG(MeasValue) AS VAvg,
       SUM(CASE WHEN Quality = 'G' THEN 1 ELSE 0 END) AS NGood
  FROM dbo.Measurement
 GROUP BY SensorId, CAST(MeasuredAt AS date);
GO

IF OBJECT_ID(N'dbo.Meas', N'SN') IS NOT NULL DROP SYNONYM dbo.Meas;
CREATE SYNONYM dbo.Meas FOR dbo.Measurement;
GO

/* =====================================================================
   Часть II. Персонал и склад
   ===================================================================== */

/* 1. Аудит остатков: одна строка журнала на каждую изменённую строку */
CREATE OR ALTER TRIGGER dbo.trg_Stock_Audit
ON dbo.Stock
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO dbo.StockAudit (WarehouseId, PartId, OldQty, NewQty)
    SELECT COALESCE(i.WarehouseId, d.WarehouseId),
           COALESCE(i.PartId, d.PartId),
           d.Quantity,
           i.Quantity
      FROM inserted i
      FULL OUTER JOIN deleted d
        ON d.WarehouseId = i.WarehouseId AND d.PartId = i.PartId
     WHERE ISNULL(i.Quantity, -1) <> ISNULL(d.Quantity, -1);
END;
GO

/* 2. Запрет пересекающихся отсутствий одного сотрудника */
CREATE OR ALTER TRIGGER dbo.trg_EmployeeAbsence_NoOverlap
ON dbo.EmployeeAbsence
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1
                 FROM inserted i
                 JOIN dbo.EmployeeAbsence a
                   ON a.EmployeeId = i.EmployeeId
                  AND a.AbsenceId <> i.AbsenceId
                  AND a.StartsAt < i.EndsAt
                  AND i.StartsAt < a.EndsAt)
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 51001, N'Периоды отсутствия сотрудника пересекаются', 1;
    END
END;
GO

/* 3. Скалярная функция: полных лет на дату */
CREATE OR ALTER FUNCTION dbo.fn_EmployeeAge (@BirthDate date, @OnDate date)
RETURNS int
WITH SCHEMABINDING
AS
BEGIN
    RETURN DATEDIFF(year, @BirthDate, @OnDate)
           - CASE WHEN DATEADD(year, DATEDIFF(year, @BirthDate, @OnDate), @BirthDate) > @OnDate
                  THEN 1 ELSE 0 END;
END;
GO

/* 4. Табличная (inline) функция: допуски сотрудника с признаком действия */
CREATE OR ALTER FUNCTION dbo.fn_EmployeeQualifications (@EmployeeId uniqueidentifier, @OnDate date)
RETURNS TABLE
AS
RETURN
    SELECT q.QualificationCode,
           q.QualificationName,
           eq.IssuedOn,
           eq.ExpiresOn,
           eq.CertificateNo,
           CAST(CASE WHEN @OnDate BETWEEN eq.IssuedOn AND eq.ExpiresOn THEN 1 ELSE 0 END AS bit) AS IsValid
      FROM dbo.EmployeeQualification eq
      JOIN dbo.Qualification q ON q.QualificationCode = eq.QualificationCode
     WHERE eq.EmployeeId = @EmployeeId;
GO

/* 5. Процедура, возвращающая набор строк (в PostgreSQL — функция RETURNS TABLE) */
CREATE OR ALTER PROCEDURE dbo.usp_StockReport
    @WarehouseCode varchar(10) = NULL,
    @Top           int         = 50
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (@Top)
           w.WarehouseCode,
           p.PartNo,
           p.PartName,
           s.Quantity,
           s.MinQuantity,
           s.MinQuantity - s.Quantity AS Shortage
      FROM dbo.Stock s WITH (NOLOCK)
      JOIN dbo.Warehouse w ON w.WarehouseId = s.WarehouseId
      JOIN dbo.SparePart p ON p.PartId = s.PartId
     WHERE s.Quantity < s.MinQuantity
       AND (@WarehouseCode IS NULL OR w.WarehouseCode = @WarehouseCode)
     ORDER BY Shortage DESC, w.WarehouseCode, p.PartNo;
END;
GO

/* 6. Приёмка заказа: MERGE в остатки, OUTPUT $action, транзакция, TRY/CATCH */
CREATE OR ALTER PROCEDURE dbo.usp_ReceivePurchaseOrder
    @PoNo         varchar(20),
    @Inserted     int = NULL OUTPUT,
    @Updated      int = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @PoId int, @WarehouseId smallint, @Status varchar(10);
    DECLARE @actions TABLE (act nvarchar(10));

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @PoId = PurchaseOrderId, @WarehouseId = WarehouseId, @Status = PoStatus
          FROM dbo.PurchaseOrder WITH (UPDLOCK)
         WHERE PoNo = @PoNo;

        IF @@ROWCOUNT = 0
            THROW 51010, N'Заказ не найден', 1;
        IF @Status <> 'SENT'
            THROW 51011, N'Принять можно только отправленный заказ', 1;

        MERGE dbo.Stock AS t
        USING (SELECT PartId, SUM(Quantity) AS Qty
                 FROM dbo.PurchaseOrderLine
                WHERE PurchaseOrderId = @PoId
                GROUP BY PartId) AS s
           ON t.WarehouseId = @WarehouseId AND t.PartId = s.PartId
        WHEN MATCHED THEN
            UPDATE SET t.Quantity = t.Quantity + s.Qty, t.UpdatedAt = SYSUTCDATETIME()
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (WarehouseId, PartId, Quantity, MinQuantity)
            VALUES (@WarehouseId, s.PartId, s.Qty, 0)
        OUTPUT $action INTO @actions;

        UPDATE dbo.PurchaseOrder SET PoStatus = 'RECEIVED' WHERE PurchaseOrderId = @PoId;

        SELECT @Inserted = SUM(CASE WHEN act = N'INSERT' THEN 1 ELSE 0 END),
               @Updated  = SUM(CASE WHEN act = N'UPDATE' THEN 1 ELSE 0 END)
          FROM @actions;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* 7. Создание сотрудника: GUID по умолчанию возвращается через OUTPUT INTO
      (SCOPE_IDENTITY() для uniqueidentifier не работает) */
CREATE OR ALTER PROCEDURE dbo.usp_CreateEmployee
    @PersonnelNo char(8),
    @LastName    nvarchar(60),
    @FirstName   nvarchar(60),
    @MiddleName  nvarchar(60) = NULL,
    @BirthDate   date,
    @HireDate    date,
    @PositionId  smallint,
    @OrgUnitId   int,
    @Email       varchar(120) = NULL,
    @EmployeeId  uniqueidentifier OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ids TABLE (id uniqueidentifier);
    INSERT INTO dbo.Employee (PersonnelNo, LastName, FirstName, MiddleName, BirthDate, HireDate, PositionId, OrgUnitId, Email)
    OUTPUT inserted.EmployeeId INTO @ids
    VALUES (@PersonnelNo, @LastName, @FirstName, @MiddleName, @BirthDate, @HireDate, @PositionId, @OrgUnitId, @Email);
    SELECT @EmployeeId = id FROM @ids;
END;
GO

/* 8. Представления */
-- Тернарная «поставка» восстанавливается соединением трёх проекций (5НФ)
CREATE OR ALTER VIEW dbo.vSupply
AS
SELECT sp.SupplierId, sp.PartId, sf.FacilityId
  FROM dbo.SupplierPart sp
  JOIN dbo.SupplierFacility sf ON sf.SupplierId = sp.SupplierId
  JOIN dbo.PartFacility pf     ON pf.PartId = sp.PartId AND pf.FacilityId = sf.FacilityId;
GO

-- Карточка сотрудника: STRING_AGG и OUTER APPLY
CREATE OR ALTER VIEW dbo.vEmployeeCard
AS
SELECT e.EmployeeId,
       e.PersonnelNo,
       e.FullName,
       p.PositionName,
       e.OrgUnitId,
       dbo.fn_EmployeeAge(e.BirthDate, CAST(GETDATE() AS date)) AS Age,
       ph.Phones,
       lq.QualificationCode AS LastQualification,
       lq.ExpiresOn         AS LastQualificationExpires
  FROM dbo.Employee e
  JOIN dbo.Position p ON p.PositionId = e.PositionId
  OUTER APPLY (SELECT STRING_AGG(x.PhoneNo, ', ') WITHIN GROUP (ORDER BY x.PhoneNo) AS Phones
                 FROM dbo.EmployeePhone x
                WHERE x.EmployeeId = e.EmployeeId) ph
  OUTER APPLY (SELECT TOP (1) q.QualificationCode, q.ExpiresOn
                 FROM dbo.EmployeeQualification q
                WHERE q.EmployeeId = e.EmployeeId
                ORDER BY q.IssuedOn DESC, q.QualificationCode) lq;
GO

-- Стоимость заказов (итог вычисляется, а не хранится)
CREATE OR ALTER VIEW dbo.vPurchaseOrderTotal
AS
SELECT po.PurchaseOrderId, po.PoNo, po.PoStatus,
       SUM(l.Quantity * l.UnitPrice) AS TotalAmount,
       COUNT(*)                      AS LineCount
  FROM dbo.PurchaseOrder po
  JOIN dbo.PurchaseOrderLine l ON l.PurchaseOrderId = po.PurchaseOrderId
 GROUP BY po.PurchaseOrderId, po.PoNo, po.PoStatus;
GO

-- Иерархия категорий: родитель — GetAncestor(1), глубина — GetLevel()
CREATE OR ALTER VIEW dbo.vPartCategoryTree
AS
SELECT c.CategoryId, c.CategoryNode.ToString() AS CategoryNode, CAST(c.CategoryNode.GetLevel() AS int) AS Depth,
       c.CategoryName, p.CategoryName AS ParentName
  FROM dbo.PartCategory c
  LEFT JOIN dbo.PartCategory p ON p.CategoryNode = c.CategoryNode.GetAncestor(1) AND c.CategoryNode.GetLevel() > 1;
GO

-- Выгрузка иерархии текстом (hierarchyid -> '/1/2/') — для внешних инструментов
CREATE OR ALTER VIEW dbo.vPartCategoryExport
AS
SELECT CategoryId, CategoryNode.ToString() AS NodePath, CategoryName
  FROM dbo.PartCategory;
GO
