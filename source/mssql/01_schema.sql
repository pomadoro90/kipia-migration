/* =====================================================================
   Источник: Microsoft SQL Server 2022, база Kipia, схема dbo — вся модель
   (41 таблица) «КИПиА газотранспортного предприятия»: оборудование и
   измерения, персонал и склад запчастей.

   Модель нормализована (НФБК; 4НФ — телефоны и допуски отдельно;
   5НФ — тройка поставщик/деталь/объект; история статусов — 6НФ).
   Имена — в стиле SQL Server (PascalCase): EmployeeAbsence.StartsAt.
   Запуск: sqlcmd -S localhost -U sa -P <пароль> -C -I -i 01_schema.sql
   ===================================================================== */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;   -- обязательно для PERSISTED-столбцов и фильтрованных индексов
SET ANSI_NULLS ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
GO
IF DB_ID(N'Kipia') IS NOT NULL
BEGIN
    ALTER DATABASE Kipia SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE Kipia;
END
GO
-- Регистронезависимое сравнение (CI) — поведение по умолчанию в MS SQL,
-- которое PostgreSQL по умолчанию НЕ воспроизводит.
CREATE DATABASE Kipia COLLATE Cyrillic_General_CI_AS;
GO
-- Простая модель восстановления: массовая загрузка 10 млн строк
-- с TABLOCK протоколируется минимально
ALTER DATABASE Kipia SET RECOVERY SIMPLE;
GO
USE Kipia;
GO

/* =====================================================================
   Часть I. Оборудование и измерения
   ===================================================================== */
CREATE TABLE dbo.OrgUnitType (
    UnitTypeCode  char(3)      NOT NULL CONSTRAINT PK_OrgUnitType PRIMARY KEY,
    TypeName      nvarchar(60) NOT NULL CONSTRAINT UQ_OrgUnitType_Name UNIQUE
);

CREATE TABLE dbo.FacilityType (
    FacilityTypeCode char(3)      NOT NULL CONSTRAINT PK_FacilityType PRIMARY KEY,
    TypeName         nvarchar(80) NOT NULL CONSTRAINT UQ_FacilityType_Name UNIQUE
);

CREATE TABLE dbo.Manufacturer (
    ManufacturerId   int           IDENTITY(1,1) NOT NULL CONSTRAINT PK_Manufacturer PRIMARY KEY,
    ManufacturerName nvarchar(120) NOT NULL CONSTRAINT UQ_Manufacturer_Name UNIQUE,
    CountryCode      char(2)       NOT NULL,
    -- при CI-коллации [A-Z] совпадает и со строчными: сравнение в двоичной коллации
    CONSTRAINT CK_Manufacturer_Country CHECK (CountryCode COLLATE Latin1_General_BIN LIKE '[A-Z][A-Z]')
);

CREATE TABLE dbo.MeasUnit (
    MeasUnitCode  varchar(10)  NOT NULL CONSTRAINT PK_MeasUnit PRIMARY KEY,
    UnitName      nvarchar(40) NOT NULL CONSTRAINT UQ_MeasUnit_Name UNIQUE,
    QuantityName  nvarchar(60) NOT NULL
);

CREATE TABLE dbo.EquipmentType (
    EquipmentTypeId smallint      IDENTITY(1,1) NOT NULL CONSTRAINT PK_EquipmentType PRIMARY KEY,
    TypeCode        varchar(10)   NOT NULL CONSTRAINT UQ_EquipmentType_Code UNIQUE,
    TypeName        nvarchar(120) NOT NULL CONSTRAINT UQ_EquipmentType_Name UNIQUE,
    EquipmentClass  char(1)       NOT NULL CONSTRAINT CK_EquipmentType_Class CHECK (EquipmentClass IN ('S','V','O'))
);

CREATE TABLE dbo.EquipStatus (
    StatusCode  varchar(16)  NOT NULL CONSTRAINT PK_EquipStatus PRIMARY KEY,
    StatusName  nvarchar(60) NOT NULL CONSTRAINT UQ_EquipStatus_Name UNIQUE
);

CREATE TABLE dbo.MaintType (
    MaintTypeCode varchar(4)   NOT NULL CONSTRAINT PK_MaintType PRIMARY KEY,
    TypeName      nvarchar(80) NOT NULL CONSTRAINT UQ_MaintType_Name UNIQUE
);

-- Оргструктура (рекурсивная связь). UNIQUE в MS SQL считает NULL равными:
-- два корня с одним именем недопустимы (как в Oracle).
CREATE TABLE dbo.OrgUnit (
    OrgUnitId     int           IDENTITY(1,1) NOT NULL CONSTRAINT PK_OrgUnit PRIMARY KEY,
    ParentId      int           NULL CONSTRAINT FK_OrgUnit_Parent REFERENCES dbo.OrgUnit (OrgUnitId),
    UnitTypeCode  char(3)       NOT NULL CONSTRAINT FK_OrgUnit_Type REFERENCES dbo.OrgUnitType (UnitTypeCode),
    UnitCode      varchar(20)   NOT NULL CONSTRAINT UQ_OrgUnit_Code UNIQUE,
    UnitName      nvarchar(200) NOT NULL,
    CONSTRAINT UQ_OrgUnit_ParentName UNIQUE (ParentId, UnitName),
    CONSTRAINT CK_OrgUnit_NotSelf CHECK (ParentId <> OrgUnitId)
);
CREATE INDEX IX_OrgUnit_Parent ON dbo.OrgUnit (ParentId);

CREATE TABLE dbo.Facility (
    FacilityId       int           IDENTITY(1,1) NOT NULL CONSTRAINT PK_Facility PRIMARY KEY,
    OrgUnitId        int           NOT NULL CONSTRAINT FK_Facility_OrgUnit REFERENCES dbo.OrgUnit (OrgUnitId),
    FacilityTypeCode char(3)       NOT NULL CONSTRAINT FK_Facility_Type REFERENCES dbo.FacilityType (FacilityTypeCode),
    FacilityCode     varchar(20)   NOT NULL CONSTRAINT UQ_Facility_Code UNIQUE,
    FacilityName     nvarchar(200) NOT NULL,
    Latitude         decimal(9,6)  NOT NULL CONSTRAINT CK_Facility_Lat CHECK (Latitude  BETWEEN -90  AND 90),
    Longitude        decimal(9,6)  NOT NULL CONSTRAINT CK_Facility_Lon CHECK (Longitude BETWEEN -180 AND 180),
    CommissionedOn   date          NOT NULL,
    CONSTRAINT UQ_Facility_Coords UNIQUE (Latitude, Longitude)
);
CREATE INDEX IX_Facility_OrgUnit ON dbo.Facility (OrgUnitId);

-- Модели: супертип + подтипы 1:1
CREATE TABLE dbo.EquipmentModel (
    ModelId          int           IDENTITY(1,1) NOT NULL CONSTRAINT PK_EquipmentModel PRIMARY KEY,
    ManufacturerId   int           NOT NULL CONSTRAINT FK_Model_Manufacturer REFERENCES dbo.Manufacturer (ManufacturerId),
    EquipmentTypeId  smallint      NOT NULL CONSTRAINT FK_Model_Type REFERENCES dbo.EquipmentType (EquipmentTypeId),
    ModelName        nvarchar(80)  NOT NULL,
    SpecJson         nvarchar(max) NULL CONSTRAINT CK_Model_SpecJson CHECK (ISJSON(SpecJson) = 1),
    CONSTRAINT UQ_Model_Name UNIQUE (ManufacturerId, ModelName)
);
CREATE INDEX IX_Model_Type ON dbo.EquipmentModel (EquipmentTypeId);

CREATE TABLE dbo.SensorModel (
    ModelId             int          NOT NULL CONSTRAINT PK_SensorModel PRIMARY KEY
                                     CONSTRAINT FK_SensorModel_Model REFERENCES dbo.EquipmentModel (ModelId) ON DELETE CASCADE,
    MeasUnitCode        varchar(10)  NOT NULL CONSTRAINT FK_SensorModel_Unit REFERENCES dbo.MeasUnit (MeasUnitCode),
    RangeMin            float        NOT NULL,
    RangeMax            float        NOT NULL,
    AccuracyClass       decimal(5,3) NOT NULL CONSTRAINT CK_SensorModel_Acc CHECK (AccuracyClass > 0),
    CalibIntervalMonths smallint     NOT NULL CONSTRAINT CK_SensorModel_Interval CHECK (CalibIntervalMonths BETWEEN 1 AND 120),
    CONSTRAINT CK_SensorModel_Range CHECK (RangeMax > RangeMin)
);

CREATE TABLE dbo.ValveModel (
    ModelId    int          NOT NULL CONSTRAINT PK_ValveModel PRIMARY KEY
                            CONSTRAINT FK_ValveModel_Model REFERENCES dbo.EquipmentModel (ModelId) ON DELETE CASCADE,
    Dn         smallint     NOT NULL CONSTRAINT CK_ValveModel_Dn CHECK (Dn > 0),
    Pn         decimal(5,1) NOT NULL CONSTRAINT CK_ValveModel_Pn CHECK (Pn > 0),
    DriveType  varchar(10)  NOT NULL CONSTRAINT CK_ValveModel_Drive CHECK (DriveType IN ('MANUAL','PNEUMATIC','ELECTRIC','HYDRAULIC'))
);

-- Экземпляры оборудования
CREATE TABLE dbo.Equipment (
    EquipmentId  int         IDENTITY(1,1) NOT NULL CONSTRAINT PK_Equipment PRIMARY KEY,
    ModelId      int         NOT NULL CONSTRAINT FK_Equipment_Model REFERENCES dbo.EquipmentModel (ModelId),
    SerialNo     varchar(40) NOT NULL,
    FacilityId   int         NOT NULL CONSTRAINT FK_Equipment_Facility REFERENCES dbo.Facility (FacilityId),
    InstalledOn  date        NOT NULL,
    Passport     xml         NULL,           -- электронный паспорт изделия
    CONSTRAINT UQ_Equipment_Serial UNIQUE (ModelId, SerialNo)
);
CREATE INDEX IX_Equipment_Facility ON dbo.Equipment (FacilityId);

CREATE TABLE dbo.Sensor (
    EquipmentId  int         NOT NULL CONSTRAINT PK_Sensor PRIMARY KEY
                             CONSTRAINT FK_Sensor_Equipment REFERENCES dbo.Equipment (EquipmentId) ON DELETE CASCADE,
    Tag          varchar(30) NOT NULL CONSTRAINT UQ_Sensor_Tag UNIQUE,
    SetpointLow  float       NULL,
    SetpointHigh float       NULL,
    CONSTRAINT CK_Sensor_Setpoints CHECK (SetpointLow IS NULL OR SetpointHigh IS NULL OR SetpointHigh > SetpointLow)
);

CREATE TABLE dbo.Valve (
    EquipmentId    int         NOT NULL CONSTRAINT PK_Valve PRIMARY KEY
                               CONSTRAINT FK_Valve_Equipment REFERENCES dbo.Equipment (EquipmentId) ON DELETE CASCADE,
    Tag            varchar(30) NOT NULL CONSTRAINT UQ_Valve_Tag UNIQUE,
    NormalPosition char(1)     NOT NULL CONSTRAINT CK_Valve_Position CHECK (NormalPosition IN ('O','C'))
);

-- 6НФ: ключ + момент начала + единственный атрибут
CREATE TABLE dbo.EquipStatusHist (
    EquipmentId int          NOT NULL CONSTRAINT FK_StatusHist_Equipment REFERENCES dbo.Equipment (EquipmentId) ON DELETE CASCADE,
    ValidFrom   datetime2(0) NOT NULL,
    StatusCode  varchar(16)  NOT NULL CONSTRAINT FK_StatusHist_Status REFERENCES dbo.EquipStatus (StatusCode),
    CONSTRAINT PK_EquipStatusHist PRIMARY KEY (EquipmentId, ValidFrom)
);

/* ---------------------------------------------------------------------
   Измерения: секционирование по месяцам (функция + схема секционирования).
   MeasuredAt — UTC в datetime2 (смещение не хранится).
   --------------------------------------------------------------------- */
CREATE PARTITION FUNCTION PF_Month (datetime2(0)) AS RANGE RIGHT FOR VALUES
    ('2025-01-01', '2025-02-01', '2025-03-01', '2025-04-01', '2025-05-01', '2025-06-01',
     '2025-07-01', '2025-08-01', '2025-09-01', '2025-10-01', '2025-11-01', '2025-12-01',
     '2026-01-01', '2026-02-01', '2026-03-01', '2026-04-01', '2026-05-01', '2026-06-01',
     '2026-07-01', '2026-08-01', '2026-09-01', '2026-10-01', '2026-11-01', '2026-12-01',
     '2027-01-01', '2027-02-01', '2027-03-01', '2027-04-01', '2027-05-01', '2027-06-01',
     '2027-07-01', '2027-08-01', '2027-09-01', '2027-10-01', '2027-11-01', '2027-12-01',
     '2028-01-01');
CREATE PARTITION SCHEME PS_Month AS PARTITION PF_Month ALL TO ([PRIMARY]);

CREATE TABLE dbo.Measurement (
    SensorId    int          NOT NULL CONSTRAINT FK_Measurement_Sensor REFERENCES dbo.Sensor (EquipmentId),
    MeasuredAt  datetime2(0) NOT NULL,
    MeasValue   float        NOT NULL,
    Quality     char(1)      NOT NULL CONSTRAINT DF_Measurement_Quality DEFAULT ('G')
                             CONSTRAINT CK_Measurement_Quality CHECK (Quality IN ('G','U','B')),
    CONSTRAINT PK_Measurement PRIMARY KEY CLUSTERED (SensorId, MeasuredAt) ON PS_Month (MeasuredAt)
) ON PS_Month (MeasuredAt);

CREATE TABLE dbo.AlarmEvent (
    SensorId   int          NOT NULL,
    RaisedAt   datetime2(0) NOT NULL,
    AlarmKind  char(2)      NOT NULL CONSTRAINT CK_Alarm_Kind CHECK (AlarmKind IN ('LO','HI')),
    ClearedAt  datetime2(0) NULL,
    CONSTRAINT PK_AlarmEvent PRIMARY KEY (SensorId, RaisedAt),
    CONSTRAINT FK_Alarm_Measurement FOREIGN KEY (SensorId, RaisedAt) REFERENCES dbo.Measurement (SensorId, MeasuredAt),
    CONSTRAINT CK_Alarm_Cleared CHECK (ClearedAt IS NULL OR ClearedAt > RaisedAt)
);
-- открытые тревоги: фильтрованный индекс
CREATE INDEX IX_Alarm_Open ON dbo.AlarmEvent (SensorId) WHERE ClearedAt IS NULL;

-- Техническое обслуживание. Типа «интервал» в SQL Server нет:
-- плановая длительность хранится в минутах.
CREATE TABLE dbo.MaintOrder (
    OrderId          int               IDENTITY(1,1) NOT NULL CONSTRAINT PK_MaintOrder PRIMARY KEY,
    OrderNo          varchar(20)       NOT NULL CONSTRAINT UQ_MaintOrder_No UNIQUE,
    EquipmentId      int               NOT NULL CONSTRAINT FK_MaintOrder_Equipment REFERENCES dbo.Equipment (EquipmentId),
    MaintTypeCode    varchar(4)        NOT NULL CONSTRAINT FK_MaintOrder_Type REFERENCES dbo.MaintType (MaintTypeCode),
    PlannedStart     datetime2(0)      NOT NULL,
    PlannedDuration  int               NOT NULL CONSTRAINT CK_MaintOrder_Duration CHECK (PlannedDuration > 0),  -- минуты
    ActualStart      datetimeoffset(0) NULL,
    ActualEnd        datetimeoffset(0) NULL,
    OrderStatus      varchar(10)       NOT NULL CONSTRAINT DF_MaintOrder_Status DEFAULT ('PLANNED')
                     CONSTRAINT CK_MaintOrder_Status CHECK (OrderStatus IN ('PLANNED','IN_WORK','DONE','CANCELLED')),
    Description      nvarchar(max)     NULL,
    CONSTRAINT CK_MaintOrder_Actual CHECK (ActualEnd IS NULL OR (ActualStart IS NOT NULL AND ActualEnd > ActualStart)),
    CONSTRAINT CK_MaintOrder_Done CHECK (OrderStatus <> 'DONE' OR ActualEnd IS NOT NULL)
);
CREATE INDEX IX_MaintOrder_Equipment ON dbo.MaintOrder (EquipmentId);
CREATE INDEX IX_MaintOrder_Planned ON dbo.MaintOrder (PlannedStart);

CREATE TABLE dbo.MaintTask (
    OrderId   int           NOT NULL CONSTRAINT FK_MaintTask_Order REFERENCES dbo.MaintOrder (OrderId) ON DELETE CASCADE,
    [LineNo]  smallint      NOT NULL CONSTRAINT CK_MaintTask_Line CHECK ([LineNo] > 0),   -- LINENO — зарезервированное слово T-SQL
    TaskText  nvarchar(400) NOT NULL,
    DoneFlag  bit           NOT NULL CONSTRAINT DF_MaintTask_Done DEFAULT (0),
    CONSTRAINT PK_MaintTask PRIMARY KEY (OrderId, [LineNo])
);

CREATE TABLE dbo.ErrorLog (
    LogId       bigint         IDENTITY(1,1) NOT NULL CONSTRAINT PK_ErrorLog PRIMARY KEY,
    LoggedAt    datetime2(6)   NOT NULL CONSTRAINT DF_ErrorLog_LoggedAt DEFAULT SYSDATETIME(),
    SourceName  nvarchar(128)  NOT NULL,
    Message     nvarchar(4000) NOT NULL
);
GO

/* =====================================================================
   Часть II. Персонал и склад
   ===================================================================== */
CREATE TABLE dbo.Position (
    PositionId      smallint      IDENTITY(1,1) NOT NULL CONSTRAINT PK_Position PRIMARY KEY,
    PositionName    nvarchar(100) NOT NULL CONSTRAINT UQ_Position_Name UNIQUE,
    Grade           tinyint       NOT NULL CONSTRAINT CK_Position_Grade CHECK (Grade BETWEEN 1 AND 18)
);

CREATE TABLE dbo.Qualification (
    QualificationCode varchar(10)   NOT NULL CONSTRAINT PK_Qualification PRIMARY KEY,
    QualificationName nvarchar(200) NOT NULL CONSTRAINT UQ_Qualification_Name UNIQUE
);

/* ---------------------------------------------------------------------
   Сотрудники
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Employee (
    EmployeeId   uniqueidentifier NOT NULL
                 CONSTRAINT DF_Employee_Id DEFAULT NEWSEQUENTIALID()
                 CONSTRAINT PK_Employee PRIMARY KEY NONCLUSTERED,
    PersonnelNo  char(8)          NOT NULL,
    LastName     nvarchar(60)     NOT NULL,
    FirstName    nvarchar(60)     NOT NULL,
    MiddleName   nvarchar(60)     NULL,
    -- вычисляемый столбец: поддерживается СУБД, независимо не изменяется
    FullName     AS (LastName + N' ' + FirstName + ISNULL(N' ' + MiddleName, N'')) PERSISTED,
    BirthDate    date             NOT NULL,
    HireDate     date             NOT NULL,
    PositionId   smallint         NOT NULL CONSTRAINT FK_Employee_Position REFERENCES dbo.Position (PositionId),
    OrgUnitId    int              NOT NULL CONSTRAINT FK_Employee_OrgUnit REFERENCES dbo.OrgUnit (OrgUnitId),
    Email        varchar(120)     NULL,
    IsActive     bit              NOT NULL CONSTRAINT DF_Employee_IsActive DEFAULT (1),
    RowVer       rowversion       NOT NULL,
    CONSTRAINT UQ_Employee_PersonnelNo UNIQUE CLUSTERED (PersonnelNo),
    CONSTRAINT CK_Employee_Age   CHECK (HireDate >= DATEADD(year, 18, BirthDate)),
    CONSTRAINT CK_Employee_Email CHECK (Email LIKE '%_@_%._%')
);
-- UNIQUE-ограничение в MS SQL допускает только ОДИН NULL, поэтому
-- уникальность e-mail реализована фильтрованным индексом.
-- Из-за CI-collation 'Ivanov@x.ru' и 'ivanov@x.ru' — дубликаты.
CREATE UNIQUE NONCLUSTERED INDEX UX_Employee_Email ON dbo.Employee (Email) WHERE Email IS NOT NULL;
CREATE INDEX IX_Employee_Position ON dbo.Employee (PositionId);
CREATE INDEX IX_Employee_OrgUnit  ON dbo.Employee (OrgUnitId);

-- Многозначный атрибут вынесен в отдельную таблицу (1НФ/4НФ)
CREATE TABLE dbo.EmployeePhone (
    EmployeeId  uniqueidentifier NOT NULL
                CONSTRAINT FK_EmployeePhone_Employee REFERENCES dbo.Employee (EmployeeId) ON DELETE CASCADE,
    PhoneNo     varchar(20)      NOT NULL CONSTRAINT CK_EmployeePhone_No CHECK (PhoneNo LIKE '+7[0-9]%' AND LEN(PhoneNo) = 12),
    PhoneKind   char(1)          NOT NULL CONSTRAINT CK_EmployeePhone_Kind CHECK (PhoneKind IN ('M','W','H')),
    CONSTRAINT PK_EmployeePhone PRIMARY KEY (EmployeeId, PhoneNo)
);

-- M:N сотрудник × допуск с атрибутами
CREATE TABLE dbo.EmployeeQualification (
    EmployeeId        uniqueidentifier NOT NULL
                      CONSTRAINT FK_EmpQual_Employee REFERENCES dbo.Employee (EmployeeId) ON DELETE CASCADE,
    QualificationCode varchar(10)      NOT NULL
                      CONSTRAINT FK_EmpQual_Qualification REFERENCES dbo.Qualification (QualificationCode),
    IssuedOn          date             NOT NULL,
    ExpiresOn         date             NOT NULL,
    CertificateNo     varchar(30)      NOT NULL CONSTRAINT UQ_EmpQual_Certificate UNIQUE,
    CONSTRAINT PK_EmployeeQualification PRIMARY KEY (EmployeeId, QualificationCode, IssuedOn),
    CONSTRAINT CK_EmpQual_Dates CHECK (ExpiresOn > IssuedOn)
);

-- Отсутствия: пересечение периодов одного сотрудника запрещено
-- триггером (в PostgreSQL заменяется декларативным EXCLUDE)
CREATE TABLE dbo.EmployeeAbsence (
    AbsenceId    int              IDENTITY(1,1) NOT NULL CONSTRAINT PK_EmployeeAbsence PRIMARY KEY,
    EmployeeId   uniqueidentifier NOT NULL
                 CONSTRAINT FK_Absence_Employee REFERENCES dbo.Employee (EmployeeId) ON DELETE CASCADE,
    StartsAt     datetime2(0)     NOT NULL,
    EndsAt       datetime2(0)     NOT NULL,
    Reason       varchar(10)      NOT NULL CONSTRAINT CK_Absence_Reason CHECK (Reason IN ('VACATION','SICK','TRAINING','TRIP')),
    CONSTRAINT UQ_Absence_Start UNIQUE (EmployeeId, StartsAt),
    CONSTRAINT CK_Absence_Period CHECK (EndsAt > StartsAt)
);

-- Поверка средств измерений: дата следующей поверки НЕ хранится
CREATE TABLE dbo.Calibration (
    CalibrationId   int              IDENTITY(1,1) NOT NULL CONSTRAINT PK_Calibration PRIMARY KEY,
    SensorId        int              NOT NULL CONSTRAINT FK_Calibration_Sensor REFERENCES dbo.Sensor (EquipmentId),
    CalibratedOn    date             NOT NULL,
    Result          char(1)          NOT NULL CONSTRAINT CK_Calibration_Result CHECK (Result IN ('P','F')),
    MaxErrorPct     decimal(6,3)     NOT NULL CONSTRAINT CK_Calibration_Error CHECK (MaxErrorPct >= 0),
    CertificateNo   nvarchar(30)     NOT NULL CONSTRAINT UQ_Calibration_Cert UNIQUE,
    CertificateScan varbinary(max)   NULL,
    PerformedBy     uniqueidentifier NOT NULL CONSTRAINT FK_Calibration_PerformedBy REFERENCES dbo.Employee (EmployeeId),
    CONSTRAINT UQ_Calibration_SensorDay UNIQUE (SensorId, CalibratedOn)
);
CREATE INDEX IX_Calibration_PerformedBy ON dbo.Calibration (PerformedBy);

-- M:N сотрудник × наряд на ТО
CREATE TABLE dbo.MaintAssignment (
    OrderId        int              NOT NULL CONSTRAINT FK_Assignment_Order REFERENCES dbo.MaintOrder (OrderId) ON DELETE CASCADE,
    EmployeeId     uniqueidentifier NOT NULL
                   CONSTRAINT FK_Assignment_Employee REFERENCES dbo.Employee (EmployeeId),
    AssignmentRole varchar(6)       NOT NULL CONSTRAINT CK_Assignment_Role CHECK (AssignmentRole IN ('LEAD','MEMBER')),
    CONSTRAINT PK_MaintAssignment PRIMARY KEY (OrderId, EmployeeId)
);
-- ровно один ответственный на наряд: фильтрованный уникальный индекс
CREATE UNIQUE INDEX UX_Assignment_Lead ON dbo.MaintAssignment (OrderId) WHERE AssignmentRole = 'LEAD';
CREATE INDEX IX_Assignment_Employee ON dbo.MaintAssignment (EmployeeId);

/* ---------------------------------------------------------------------
   Склад
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Warehouse (
    WarehouseId   smallint      IDENTITY(1,1) NOT NULL CONSTRAINT PK_Warehouse PRIMARY KEY,
    WarehouseCode varchar(10)   NOT NULL CONSTRAINT UQ_Warehouse_Code UNIQUE,
    WarehouseName nvarchar(120) NOT NULL CONSTRAINT UQ_Warehouse_Name UNIQUE,
    FacilityId    int           NULL CONSTRAINT FK_Warehouse_Facility REFERENCES dbo.Facility (FacilityId)
);

-- Иерархия категорий хранится типом hierarchyid (в PostgreSQL — ltree)
CREATE TABLE dbo.PartCategory (
    CategoryId    smallint      IDENTITY(1,1) NOT NULL CONSTRAINT PK_PartCategory PRIMARY KEY,
    CategoryNode  hierarchyid   NOT NULL CONSTRAINT UQ_PartCategory_Node UNIQUE,
    CategoryName  nvarchar(100) NOT NULL CONSTRAINT UQ_PartCategory_Name UNIQUE
);

CREATE TABLE dbo.SparePart (
    PartId     int           IDENTITY(1,1) NOT NULL CONSTRAINT PK_SparePart PRIMARY KEY,
    PartNo     varchar(30)   NOT NULL CONSTRAINT UQ_SparePart_No UNIQUE,
    PartName   nvarchar(200) NOT NULL,
    CategoryId smallint      NOT NULL CONSTRAINT FK_SparePart_Category REFERENCES dbo.PartCategory (CategoryId),
    Specs      nvarchar(max) NULL CONSTRAINT CK_SparePart_Specs CHECK (ISJSON(Specs) = 1),
    Photo      varbinary(max) NULL
);
CREATE INDEX IX_SparePart_Category ON dbo.SparePart (CategoryId);

-- M:N деталь × склад с количеством
CREATE TABLE dbo.Stock (
    WarehouseId smallint     NOT NULL CONSTRAINT FK_Stock_Warehouse REFERENCES dbo.Warehouse (WarehouseId),
    PartId      int          NOT NULL CONSTRAINT FK_Stock_Part REFERENCES dbo.SparePart (PartId),
    Quantity    int          NOT NULL CONSTRAINT CK_Stock_Qty CHECK (Quantity >= 0),
    MinQuantity int          NOT NULL CONSTRAINT CK_Stock_MinQty CHECK (MinQuantity >= 0),
    UpdatedAt   datetime2(3) NOT NULL CONSTRAINT DF_Stock_UpdatedAt DEFAULT SYSUTCDATETIME(),
    CONSTRAINT PK_Stock PRIMARY KEY (WarehouseId, PartId)
);
CREATE INDEX IX_Stock_Part ON dbo.Stock (PartId);

-- Журнал аудита остатков (заполняется триггером; ссылок нет намеренно —
-- запись журнала переживает удаление строки остатка)
CREATE TABLE dbo.StockAudit (
    AuditId     bigint       IDENTITY(1,1) NOT NULL CONSTRAINT PK_StockAudit PRIMARY KEY,
    WarehouseId smallint     NOT NULL,
    PartId      int          NOT NULL,
    ChangedAt   datetime2(3) NOT NULL CONSTRAINT DF_StockAudit_ChangedAt DEFAULT SYSUTCDATETIME(),
    OldQty      int          NULL,
    NewQty      int          NULL,
    ChangedBy   sysname      NOT NULL CONSTRAINT DF_StockAudit_ChangedBy DEFAULT SUSER_SNAME()
);

-- M:N деталь × тип оборудования
CREATE TABLE dbo.PartCompatibility (
    PartId          int      NOT NULL CONSTRAINT FK_PartCompat_Part REFERENCES dbo.SparePart (PartId) ON DELETE CASCADE,
    EquipmentTypeId smallint NOT NULL CONSTRAINT FK_PartCompat_EquipmentType REFERENCES dbo.EquipmentType (EquipmentTypeId),
    CONSTRAINT PK_PartCompatibility PRIMARY KEY (PartId, EquipmentTypeId)
);

/* ---------------------------------------------------------------------
   Поставщики и закупки.
   Правило предметной области (циклическое): если поставщик поставляет
   деталь, деталь используется на объекте и поставщик обслуживает объект,
   то поставщик поставляет эту деталь на этот объект. Тернарная таблица
   «поставка» тогда имеет зависимость соединения и по 5НФ
   раскладывается на три бинарные (см. представление dbo.vSupply).
   --------------------------------------------------------------------- */
CREATE TABLE dbo.Supplier (
    SupplierId   int           IDENTITY(1,1) NOT NULL CONSTRAINT PK_Supplier PRIMARY KEY,
    SupplierName nvarchar(200) NOT NULL CONSTRAINT UQ_Supplier_Name UNIQUE,
    Inn          varchar(12)   NOT NULL CONSTRAINT UQ_Supplier_Inn UNIQUE,
    Email        varchar(120)  NULL,
    CONSTRAINT CK_Supplier_Inn CHECK (LEN(Inn) IN (10, 12) AND Inn NOT LIKE '%[^0-9]%')
);

CREATE TABLE dbo.SupplierPart (
    SupplierId int NOT NULL CONSTRAINT FK_SupplierPart_Supplier REFERENCES dbo.Supplier (SupplierId),
    PartId     int NOT NULL CONSTRAINT FK_SupplierPart_Part REFERENCES dbo.SparePart (PartId),
    CONSTRAINT PK_SupplierPart PRIMARY KEY (SupplierId, PartId)
);

CREATE TABLE dbo.SupplierFacility (
    SupplierId int NOT NULL CONSTRAINT FK_SupplierFacility_Supplier REFERENCES dbo.Supplier (SupplierId),
    FacilityId int NOT NULL CONSTRAINT FK_SupplierFacility_Facility REFERENCES dbo.Facility (FacilityId),
    CONSTRAINT PK_SupplierFacility PRIMARY KEY (SupplierId, FacilityId)
);

CREATE TABLE dbo.PartFacility (
    PartId     int NOT NULL CONSTRAINT FK_PartFacility_Part REFERENCES dbo.SparePart (PartId),
    FacilityId int NOT NULL CONSTRAINT FK_PartFacility_Facility REFERENCES dbo.Facility (FacilityId),
    CONSTRAINT PK_PartFacility PRIMARY KEY (PartId, FacilityId)
);

CREATE TABLE dbo.PurchaseOrder (
    PurchaseOrderId int            IDENTITY(1,1) NOT NULL CONSTRAINT PK_PurchaseOrder PRIMARY KEY,
    PoNo            varchar(20)    NOT NULL CONSTRAINT UQ_PurchaseOrder_No UNIQUE,
    SupplierId      int            NOT NULL CONSTRAINT FK_PO_Supplier  REFERENCES dbo.Supplier (SupplierId),
    WarehouseId     smallint       NOT NULL CONSTRAINT FK_PO_Warehouse REFERENCES dbo.Warehouse (WarehouseId),
    OrderedAt       datetimeoffset(0) NOT NULL,
    PoStatus        varchar(10)    NOT NULL CONSTRAINT DF_PO_Status DEFAULT ('DRAFT')
                    CONSTRAINT CK_PO_Status CHECK (PoStatus IN ('DRAFT','SENT','RECEIVED','CANCELLED'))
);
CREATE INDEX IX_PO_Supplier ON dbo.PurchaseOrder (SupplierId);

-- Итог заказа не хранится: SUM(Quantity * UnitPrice)
CREATE TABLE dbo.PurchaseOrderLine (
    PurchaseOrderId int      NOT NULL CONSTRAINT FK_POLine_PO REFERENCES dbo.PurchaseOrder (PurchaseOrderId) ON DELETE CASCADE,
    LineNumber      smallint NOT NULL CONSTRAINT CK_POLine_LineNumber CHECK (LineNumber > 0),
    PartId          int      NOT NULL CONSTRAINT FK_POLine_Part REFERENCES dbo.SparePart (PartId),
    Quantity        int      NOT NULL CONSTRAINT CK_POLine_Qty CHECK (Quantity > 0),
    UnitPrice       money    NOT NULL CONSTRAINT CK_POLine_Price CHECK (UnitPrice >= 0),
    CONSTRAINT PK_PurchaseOrderLine PRIMARY KEY (PurchaseOrderId, LineNumber),
    CONSTRAINT UQ_POLine_Part UNIQUE (PurchaseOrderId, PartId)
);
GO
CREATE INDEX IX_SupplierFacility_Facility ON dbo.SupplierFacility (FacilityId);
CREATE INDEX IX_PartFacility_Facility ON dbo.PartFacility (FacilityId);
GO
