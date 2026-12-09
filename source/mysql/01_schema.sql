-- =====================================================================
--  Источник: MySQL 8.4, база kipia — вся модель (41 таблица)
--  «КИПиА газотранспортного предприятия»: оборудование и измерения,
--  персонал и склад запчастей.
--
--  Модель нормализована (НФБК; 4НФ — телефоны и допуски отдельно;
--  5НФ — тройка поставщик/деталь/объект; история статусов — 6НФ).
--  Особенности MySQL, важные для миграции, отмечены «MySQL:».
--  Запуск: mysql -uroot -p < 01_schema.sql
-- =====================================================================
DROP DATABASE IF EXISTS kipia;
-- MySQL: регистронезависимая, но чувствительная к диакритике коллация
-- (как Cyrillic_General_CI_AS в MS SQL): 'Ivanov' = 'ivanov', но 'е' <> 'ё'.
CREATE DATABASE kipia CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_as_ci;
SET NAMES utf8mb4;   -- клиент должен передавать UTF-8 (иначе кириллица в коде исказится)
USE kipia;
SET time_zone = '+00:00';

-- ---------------------------------------------------------------------
-- 1. Справочники оборудования
-- ---------------------------------------------------------------------
CREATE TABLE org_unit_type (
    unit_type_code  CHAR(3)       NOT NULL,
    type_name       VARCHAR(60)   NOT NULL,
    CONSTRAINT pk_org_unit_type PRIMARY KEY (unit_type_code),
    CONSTRAINT uq_org_unit_type_name UNIQUE (type_name)
) ENGINE = InnoDB;

CREATE TABLE facility_type (
    facility_type_code CHAR(3)     NOT NULL,
    type_name          VARCHAR(80) NOT NULL,
    CONSTRAINT pk_facility_type PRIMARY KEY (facility_type_code),
    CONSTRAINT uq_facility_type_name UNIQUE (type_name)
) ENGINE = InnoDB;

CREATE TABLE manufacturer (
    manufacturer_id   MEDIUMINT    NOT NULL AUTO_INCREMENT,
    manufacturer_name VARCHAR(120) NOT NULL,
    country_code      CHAR(2)      NOT NULL,
    CONSTRAINT pk_manufacturer PRIMARY KEY (manufacturer_id),
    CONSTRAINT uq_manufacturer_name UNIQUE (manufacturer_name),
    -- MySQL: REGEXP при CI-коллации не различает регистр — флаг 'c' включает различие
    CONSTRAINT ck_manufacturer_country CHECK (REGEXP_LIKE(country_code, '^[A-Z]{2}$', 'c'))
) ENGINE = InnoDB;

CREATE TABLE meas_unit (
    meas_unit_code  VARCHAR(10)  NOT NULL,
    unit_name       VARCHAR(40)  NOT NULL,
    quantity_name   VARCHAR(60)  NOT NULL,
    CONSTRAINT pk_meas_unit PRIMARY KEY (meas_unit_code),
    CONSTRAINT uq_meas_unit_name UNIQUE (unit_name)
) ENGINE = InnoDB;

CREATE TABLE equipment_type (
    equipment_type_id SMALLINT     NOT NULL AUTO_INCREMENT,
    type_code         VARCHAR(10)  NOT NULL,
    type_name         VARCHAR(120) NOT NULL,
    equipment_class   CHAR(1)      NOT NULL,
    CONSTRAINT pk_equipment_type PRIMARY KEY (equipment_type_id),
    CONSTRAINT uq_equipment_type_code UNIQUE (type_code),
    CONSTRAINT uq_equipment_type_name UNIQUE (type_name),
    CONSTRAINT ck_equipment_type_class CHECK (equipment_class IN ('S','V','O'))
) ENGINE = InnoDB;

CREATE TABLE equip_status (
    status_code  VARCHAR(16) NOT NULL,
    status_name  VARCHAR(60) NOT NULL,
    CONSTRAINT pk_equip_status PRIMARY KEY (status_code),
    CONSTRAINT uq_equip_status_name UNIQUE (status_name)
) ENGINE = InnoDB;

CREATE TABLE maint_type (
    maint_type_code VARCHAR(4)  NOT NULL,
    type_name       VARCHAR(80) NOT NULL,
    CONSTRAINT pk_maint_type PRIMARY KEY (maint_type_code),
    CONSTRAINT uq_maint_type_name UNIQUE (type_name)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- 2. Оргструктура (рекурсивная связь) и объекты
-- ---------------------------------------------------------------------
CREATE TABLE org_unit (
    org_unit_id     INT          NOT NULL AUTO_INCREMENT,
    parent_id       INT          NULL,
    unit_type_code  CHAR(3)      NOT NULL,
    unit_code       VARCHAR(20)  NOT NULL,
    unit_name       VARCHAR(200) NOT NULL,
    CONSTRAINT pk_org_unit PRIMARY KEY (org_unit_id),
    CONSTRAINT fk_org_unit_parent FOREIGN KEY (parent_id) REFERENCES org_unit (org_unit_id),
    CONSTRAINT fk_org_unit_type FOREIGN KEY (unit_type_code) REFERENCES org_unit_type (unit_type_code),
    CONSTRAINT uq_org_unit_code UNIQUE (unit_code),
    -- MySQL: в UNIQUE значения NULL различны — два корня с одним именем допустимы
    --        (в Oracle — нет). Правило «не родитель сам себе» CHECK-ом в MySQL
    --        не выразить: CHECK не может ссылаться на AUTO_INCREMENT-столбец.
    CONSTRAINT uq_org_unit_parent_name UNIQUE (parent_id, unit_name)
) ENGINE = InnoDB;

CREATE TABLE facility (
    facility_id        INT          NOT NULL AUTO_INCREMENT,
    org_unit_id        INT          NOT NULL,
    facility_type_code CHAR(3)      NOT NULL,
    facility_code      VARCHAR(20)  NOT NULL,
    facility_name      VARCHAR(200) NOT NULL,
    latitude           DECIMAL(9,6) NOT NULL,
    longitude          DECIMAL(9,6) NOT NULL,
    commissioned_on    DATE         NOT NULL,
    CONSTRAINT pk_facility PRIMARY KEY (facility_id),
    CONSTRAINT fk_facility_org_unit FOREIGN KEY (org_unit_id) REFERENCES org_unit (org_unit_id),
    CONSTRAINT fk_facility_type FOREIGN KEY (facility_type_code) REFERENCES facility_type (facility_type_code),
    CONSTRAINT uq_facility_code UNIQUE (facility_code),
    CONSTRAINT uq_facility_coords UNIQUE (latitude, longitude),
    CONSTRAINT ck_facility_lat CHECK (latitude  BETWEEN -90  AND 90),
    CONSTRAINT ck_facility_lon CHECK (longitude BETWEEN -180 AND 180)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- 3. Модели оборудования: супертип + подтипы 1:1
-- ---------------------------------------------------------------------
CREATE TABLE equipment_model (
    model_id          MEDIUMINT   NOT NULL AUTO_INCREMENT,
    manufacturer_id   MEDIUMINT   NOT NULL,
    equipment_type_id SMALLINT    NOT NULL,
    model_name        VARCHAR(80) NOT NULL,
    spec_json         JSON        NULL,          -- MySQL: собственный двоичный тип JSON
    CONSTRAINT pk_equipment_model PRIMARY KEY (model_id),
    CONSTRAINT fk_model_manufacturer FOREIGN KEY (manufacturer_id) REFERENCES manufacturer (manufacturer_id),
    CONSTRAINT fk_model_type FOREIGN KEY (equipment_type_id) REFERENCES equipment_type (equipment_type_id),
    CONSTRAINT uq_model_name UNIQUE (manufacturer_id, model_name)
) ENGINE = InnoDB;

CREATE TABLE sensor_model (
    model_id              MEDIUMINT    NOT NULL,
    meas_unit_code        VARCHAR(10)  NOT NULL,
    range_min             DOUBLE       NOT NULL,
    range_max             DOUBLE       NOT NULL,
    accuracy_class        DECIMAL(5,3) NOT NULL,
    calib_interval_months SMALLINT     NOT NULL,
    CONSTRAINT pk_sensor_model PRIMARY KEY (model_id),
    CONSTRAINT fk_sensor_model_model FOREIGN KEY (model_id) REFERENCES equipment_model (model_id) ON DELETE CASCADE,
    CONSTRAINT fk_sensor_model_unit FOREIGN KEY (meas_unit_code) REFERENCES meas_unit (meas_unit_code),
    CONSTRAINT ck_sensor_model_acc CHECK (accuracy_class > 0),
    CONSTRAINT ck_sensor_model_interval CHECK (calib_interval_months BETWEEN 1 AND 120),
    CONSTRAINT ck_sensor_model_range CHECK (range_max > range_min)
) ENGINE = InnoDB;

CREATE TABLE valve_model (
    model_id    MEDIUMINT    NOT NULL,
    dn          SMALLINT     NOT NULL,
    pn          DECIMAL(5,1) NOT NULL,
    drive_type  VARCHAR(10)  NOT NULL,
    CONSTRAINT pk_valve_model PRIMARY KEY (model_id),
    CONSTRAINT fk_valve_model_model FOREIGN KEY (model_id) REFERENCES equipment_model (model_id) ON DELETE CASCADE,
    CONSTRAINT ck_valve_model_dn CHECK (dn > 0),
    CONSTRAINT ck_valve_model_pn CHECK (pn > 0),
    CONSTRAINT ck_valve_model_drive CHECK (drive_type IN ('MANUAL','PNEUMATIC','ELECTRIC','HYDRAULIC'))
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- 4. Экземпляры оборудования
-- ---------------------------------------------------------------------
CREATE TABLE equipment (
    equipment_id INT         NOT NULL AUTO_INCREMENT,
    model_id     MEDIUMINT   NOT NULL,
    serial_no    VARCHAR(40) NOT NULL,
    facility_id  INT         NOT NULL,
    installed_on DATE        NOT NULL,
    passport     LONGTEXT    NULL,     -- MySQL: типа XML нет, документ хранится текстом
    CONSTRAINT pk_equipment PRIMARY KEY (equipment_id),
    CONSTRAINT fk_equipment_model FOREIGN KEY (model_id) REFERENCES equipment_model (model_id),
    CONSTRAINT fk_equipment_facility FOREIGN KEY (facility_id) REFERENCES facility (facility_id),
    CONSTRAINT uq_equipment_serial UNIQUE (model_id, serial_no)
) ENGINE = InnoDB;

CREATE TABLE sensor (
    equipment_id  INT         NOT NULL,
    tag           VARCHAR(30) NOT NULL,
    setpoint_low  DOUBLE      NULL,
    setpoint_high DOUBLE      NULL,
    CONSTRAINT pk_sensor PRIMARY KEY (equipment_id),
    CONSTRAINT fk_sensor_equipment FOREIGN KEY (equipment_id) REFERENCES equipment (equipment_id) ON DELETE CASCADE,
    CONSTRAINT uq_sensor_tag UNIQUE (tag),
    CONSTRAINT ck_sensor_setpoints CHECK (setpoint_low IS NULL OR setpoint_high IS NULL OR setpoint_high > setpoint_low)
) ENGINE = InnoDB;

CREATE TABLE valve (
    equipment_id    INT         NOT NULL,
    tag             VARCHAR(30) NOT NULL,
    normal_position CHAR(1)     NOT NULL,
    CONSTRAINT pk_valve PRIMARY KEY (equipment_id),
    CONSTRAINT fk_valve_equipment FOREIGN KEY (equipment_id) REFERENCES equipment (equipment_id) ON DELETE CASCADE,
    CONSTRAINT uq_valve_tag UNIQUE (tag),
    CONSTRAINT ck_valve_position CHECK (normal_position IN ('O','C'))
) ENGINE = InnoDB;

-- 6НФ: ключ + момент начала + единственный атрибут
CREATE TABLE equip_status_hist (
    equipment_id INT         NOT NULL,
    valid_from   DATETIME    NOT NULL,
    status_code  VARCHAR(16) NOT NULL,
    CONSTRAINT pk_equip_status_hist PRIMARY KEY (equipment_id, valid_from),
    CONSTRAINT fk_status_hist_equipment FOREIGN KEY (equipment_id) REFERENCES equipment (equipment_id) ON DELETE CASCADE,
    CONSTRAINT fk_status_hist_status FOREIGN KEY (status_code) REFERENCES equip_status (status_code)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- 5. Измерения. MySQL: секционированная InnoDB-таблица не может иметь
--    внешних ключей (и на неё нельзя ссылаться), поэтому measurement здесь
--    НЕ секционирована — целостность важнее. measured_at — UTC в DATETIME.
-- ---------------------------------------------------------------------
CREATE TABLE measurement (
    sensor_id   INT      NOT NULL,
    measured_at DATETIME NOT NULL,
    meas_value  DOUBLE   NOT NULL,
    quality     CHAR(1)  NOT NULL DEFAULT 'G',
    CONSTRAINT pk_measurement PRIMARY KEY (sensor_id, measured_at),
    CONSTRAINT fk_measurement_sensor FOREIGN KEY (sensor_id) REFERENCES sensor (equipment_id),
    CONSTRAINT ck_measurement_quality CHECK (quality IN ('G','U','B'))
) ENGINE = InnoDB;

CREATE TABLE alarm_event (
    sensor_id   INT      NOT NULL,
    raised_at   DATETIME NOT NULL,
    alarm_kind  CHAR(2)  NOT NULL,
    cleared_at  DATETIME NULL,
    CONSTRAINT pk_alarm_event PRIMARY KEY (sensor_id, raised_at),
    CONSTRAINT fk_alarm_measurement FOREIGN KEY (sensor_id, raised_at) REFERENCES measurement (sensor_id, measured_at),
    CONSTRAINT ck_alarm_kind CHECK (alarm_kind IN ('LO','HI')),
    CONSTRAINT ck_alarm_cleared CHECK (cleared_at IS NULL OR cleared_at > raised_at)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- 6. Техническое обслуживание
-- ---------------------------------------------------------------------
CREATE TABLE maint_order (
    order_id         INT         NOT NULL AUTO_INCREMENT,
    order_no         VARCHAR(20) NOT NULL,
    equipment_id     INT         NOT NULL,
    maint_type_code  VARCHAR(4)  NOT NULL,
    planned_start    DATETIME    NOT NULL,
    planned_duration TIME        NOT NULL,   -- MySQL: интервала нет; TIME допускает до 838 ч
    actual_start     TIMESTAMP   NULL,       -- MySQL: TIMESTAMP хранит UTC, смещение не хранит
    actual_end       TIMESTAMP   NULL,
    order_status     VARCHAR(10) NOT NULL DEFAULT 'PLANNED',
    description      TEXT        NULL,
    CONSTRAINT pk_maint_order PRIMARY KEY (order_id),
    CONSTRAINT fk_maint_order_equipment FOREIGN KEY (equipment_id) REFERENCES equipment (equipment_id),
    CONSTRAINT fk_maint_order_type FOREIGN KEY (maint_type_code) REFERENCES maint_type (maint_type_code),
    CONSTRAINT uq_maint_order_no UNIQUE (order_no),
    CONSTRAINT ck_maint_order_duration CHECK (planned_duration > '00:00:00'),
    CONSTRAINT ck_maint_order_status CHECK (order_status IN ('PLANNED','IN_WORK','DONE','CANCELLED')),
    CONSTRAINT ck_maint_order_actual CHECK (actual_end IS NULL OR (actual_start IS NOT NULL AND actual_end > actual_start)),
    CONSTRAINT ck_maint_order_done CHECK (order_status <> 'DONE' OR actual_end IS NOT NULL)
) ENGINE = InnoDB;
CREATE INDEX ix_maint_order_planned ON maint_order (planned_start);

CREATE TABLE maint_task (
    order_id  INT          NOT NULL,
    line_no   SMALLINT     NOT NULL,
    task_text VARCHAR(400) NOT NULL,
    done_flag TINYINT(1)   NOT NULL DEFAULT 0,    -- MySQL: BOOLEAN = TINYINT(1)
    CONSTRAINT pk_maint_task PRIMARY KEY (order_id, line_no),
    CONSTRAINT fk_maint_task_order FOREIGN KEY (order_id) REFERENCES maint_order (order_id) ON DELETE CASCADE,
    CONSTRAINT ck_maint_task_line CHECK (line_no > 0),
    CONSTRAINT ck_maint_task_done CHECK (done_flag IN (0, 1))
) ENGINE = InnoDB;

CREATE TABLE error_log (
    log_id      BIGINT        NOT NULL AUTO_INCREMENT,
    logged_at   DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    source_name VARCHAR(128)  NOT NULL,
    message     VARCHAR(4000) NOT NULL,
    CONSTRAINT pk_error_log PRIMARY KEY (log_id)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- 7. Персонал
-- ---------------------------------------------------------------------
CREATE TABLE position (
    position_id   SMALLINT     NOT NULL AUTO_INCREMENT,
    position_name VARCHAR(100) NOT NULL,
    grade         TINYINT      NOT NULL,
    CONSTRAINT pk_position PRIMARY KEY (position_id),
    CONSTRAINT uq_position_name UNIQUE (position_name),
    CONSTRAINT ck_position_grade CHECK (grade BETWEEN 1 AND 18)
) ENGINE = InnoDB;

CREATE TABLE qualification (
    qualification_code VARCHAR(10)  NOT NULL,
    qualification_name VARCHAR(200) NOT NULL,
    CONSTRAINT pk_qualification PRIMARY KEY (qualification_code),
    CONSTRAINT uq_qualification_name UNIQUE (qualification_name),
    CONSTRAINT ck_qualification_code_upper CHECK (CAST(qualification_code AS BINARY) = CAST(UPPER(qualification_code) AS BINARY))
) ENGINE = InnoDB;

CREATE TABLE employee (
    -- MySQL: типа uuid нет; CHAR(36) + выражение по умолчанию UUID() (версия 1)
    employee_id  CHAR(36)     NOT NULL DEFAULT (UUID()),
    personnel_no CHAR(8)      NOT NULL,
    last_name    VARCHAR(60)  NOT NULL,
    first_name   VARCHAR(60)  NOT NULL,
    middle_name  VARCHAR(60)  NULL,
    -- вычисляемый (виртуальный) столбец: не хранится, вычисляется при чтении
    full_name    VARCHAR(182) GENERATED ALWAYS AS
                 (CONCAT(last_name, ' ', first_name, COALESCE(CONCAT(' ', middle_name), ''))) VIRTUAL,
    birth_date   DATE         NOT NULL,
    hire_date    DATE         NOT NULL,
    position_id  SMALLINT     NOT NULL,
    org_unit_id  INT          NOT NULL,
    email        VARCHAR(120) NULL,
    is_active    TINYINT(1)   NOT NULL DEFAULT 1,
    CONSTRAINT pk_employee PRIMARY KEY (employee_id),
    CONSTRAINT fk_employee_position FOREIGN KEY (position_id) REFERENCES position (position_id),
    CONSTRAINT fk_employee_org_unit FOREIGN KEY (org_unit_id) REFERENCES org_unit (org_unit_id),
    CONSTRAINT uq_employee_personnel_no UNIQUE (personnel_no),
    -- MySQL: UNIQUE допускает много NULL, а CI-коллация делает e-mail регистронезависимым
    CONSTRAINT uq_employee_email UNIQUE (email),
    CONSTRAINT ck_employee_guid CHECK (REGEXP_LIKE(employee_id, '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', 'c')),
    CONSTRAINT ck_employee_age CHECK (hire_date >= birth_date + INTERVAL 18 YEAR),
    CONSTRAINT ck_employee_email CHECK (email LIKE '%_@_%._%'),
    CONSTRAINT ck_employee_active CHECK (is_active IN (0, 1))
) ENGINE = InnoDB;

CREATE TABLE employee_phone (
    employee_id CHAR(36)    NOT NULL,
    phone_no    VARCHAR(20) NOT NULL,
    phone_kind  CHAR(1)     NOT NULL,
    CONSTRAINT pk_employee_phone PRIMARY KEY (employee_id, phone_no),
    CONSTRAINT fk_employee_phone_employee FOREIGN KEY (employee_id) REFERENCES employee (employee_id) ON DELETE CASCADE,
    CONSTRAINT ck_employee_phone_no CHECK (REGEXP_LIKE(phone_no, '^[+]7[0-9]{10}$')),
    CONSTRAINT ck_employee_phone_kind CHECK (phone_kind IN ('M','W','H'))
) ENGINE = InnoDB;

CREATE TABLE employee_qualification (
    employee_id        CHAR(36)    NOT NULL,
    qualification_code VARCHAR(10) NOT NULL,
    issued_on          DATE        NOT NULL,
    expires_on         DATE        NOT NULL,
    certificate_no     VARCHAR(30) NOT NULL,
    CONSTRAINT pk_employee_qualification PRIMARY KEY (employee_id, qualification_code, issued_on),
    CONSTRAINT fk_emp_qual_employee FOREIGN KEY (employee_id) REFERENCES employee (employee_id) ON DELETE CASCADE,
    CONSTRAINT fk_emp_qual_qualification FOREIGN KEY (qualification_code) REFERENCES qualification (qualification_code),
    CONSTRAINT uq_emp_qual_certificate UNIQUE (certificate_no),
    CONSTRAINT ck_emp_qual_dates CHECK (expires_on > issued_on)
) ENGINE = InnoDB;

-- Пересечение периодов одного сотрудника запрещает триггер (02_code.sql):
-- исключающих ограничений в MySQL нет
CREATE TABLE employee_absence (
    absence_id  INT         NOT NULL AUTO_INCREMENT,
    employee_id CHAR(36)    NOT NULL,
    starts_at   DATETIME    NOT NULL,
    ends_at     DATETIME    NOT NULL,
    reason      VARCHAR(10) NOT NULL,
    CONSTRAINT pk_employee_absence PRIMARY KEY (absence_id),
    CONSTRAINT fk_absence_employee FOREIGN KEY (employee_id) REFERENCES employee (employee_id) ON DELETE CASCADE,
    CONSTRAINT uq_absence_start UNIQUE (employee_id, starts_at),
    CONSTRAINT ck_absence_reason CHECK (reason IN ('VACATION','SICK','TRAINING','TRIP')),
    CONSTRAINT ck_absence_period CHECK (ends_at > starts_at)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- 8. Поверка (поверитель — сотрудник) и назначения на наряды
-- ---------------------------------------------------------------------
CREATE TABLE calibration (
    calibration_id   INT          NOT NULL AUTO_INCREMENT,
    sensor_id        INT          NOT NULL,
    calibrated_on    DATE         NOT NULL,
    result           CHAR(1)      NOT NULL,
    max_error_pct    DECIMAL(6,3) NOT NULL,
    certificate_no   VARCHAR(30)  NOT NULL,
    certificate_scan LONGBLOB     NULL,
    performed_by     CHAR(36)     NOT NULL,
    CONSTRAINT pk_calibration PRIMARY KEY (calibration_id),
    CONSTRAINT fk_calibration_sensor FOREIGN KEY (sensor_id) REFERENCES sensor (equipment_id),
    CONSTRAINT fk_calibration_performed_by FOREIGN KEY (performed_by) REFERENCES employee (employee_id),
    CONSTRAINT uq_calibration_cert UNIQUE (certificate_no),
    CONSTRAINT uq_calibration_sensor_day UNIQUE (sensor_id, calibrated_on),
    CONSTRAINT ck_calibration_result CHECK (result IN ('P','F')),
    CONSTRAINT ck_calibration_error CHECK (max_error_pct >= 0)
) ENGINE = InnoDB;

CREATE TABLE maint_assignment (
    order_id        INT        NOT NULL,
    employee_id     CHAR(36)   NOT NULL,
    assignment_role VARCHAR(6) NOT NULL,
    CONSTRAINT pk_maint_assignment PRIMARY KEY (order_id, employee_id),
    CONSTRAINT fk_assignment_order FOREIGN KEY (order_id) REFERENCES maint_order (order_id) ON DELETE CASCADE,
    CONSTRAINT fk_assignment_employee FOREIGN KEY (employee_id) REFERENCES employee (employee_id),
    CONSTRAINT ck_assignment_role CHECK (assignment_role IN ('LEAD','MEMBER'))
) ENGINE = InnoDB;
-- Ровно один ответственный на наряд. MySQL: частичных индексов нет —
-- функциональный уникальный индекс по выражению (NULL в уникальном индексе различны)
CREATE UNIQUE INDEX ux_assignment_lead ON maint_assignment ((CASE WHEN assignment_role = 'LEAD' THEN order_id END));

-- ---------------------------------------------------------------------
-- 9. Склад
-- ---------------------------------------------------------------------
CREATE TABLE warehouse (
    warehouse_id   SMALLINT     NOT NULL AUTO_INCREMENT,
    warehouse_code VARCHAR(10)  NOT NULL,
    warehouse_name VARCHAR(120) NOT NULL,
    facility_id    INT          NULL,
    CONSTRAINT pk_warehouse PRIMARY KEY (warehouse_id),
    CONSTRAINT fk_warehouse_facility FOREIGN KEY (facility_id) REFERENCES facility (facility_id),
    CONSTRAINT uq_warehouse_code UNIQUE (warehouse_code),
    CONSTRAINT uq_warehouse_name UNIQUE (warehouse_name)
) ENGINE = InnoDB;

-- Иерархия категорий: материализованный путь '/1/2/' (типа hierarchyid нет)
CREATE TABLE part_category (
    category_id   SMALLINT     NOT NULL AUTO_INCREMENT,
    category_node VARCHAR(100) NOT NULL,
    category_name VARCHAR(100) NOT NULL,
    CONSTRAINT pk_part_category PRIMARY KEY (category_id),
    CONSTRAINT uq_part_category_node UNIQUE (category_node),
    CONSTRAINT uq_part_category_name UNIQUE (category_name),
    CONSTRAINT ck_part_category_node CHECK (REGEXP_LIKE(category_node, '^(/[0-9]+)+/$'))
) ENGINE = InnoDB;

CREATE TABLE spare_part (
    part_id     INT          NOT NULL AUTO_INCREMENT,
    part_no     VARCHAR(30)  NOT NULL,
    part_name   VARCHAR(200) NOT NULL,
    category_id SMALLINT     NOT NULL,
    specs       JSON         NULL,
    photo       LONGBLOB     NULL,
    CONSTRAINT pk_spare_part PRIMARY KEY (part_id),
    CONSTRAINT fk_spare_part_category FOREIGN KEY (category_id) REFERENCES part_category (category_id),
    CONSTRAINT uq_spare_part_no UNIQUE (part_no)
) ENGINE = InnoDB;

CREATE TABLE stock (
    warehouse_id SMALLINT    NOT NULL,
    part_id      INT         NOT NULL,
    quantity     INT         NOT NULL,
    min_quantity INT         NOT NULL,
    updated_at   DATETIME(3) NOT NULL DEFAULT (UTC_TIMESTAMP(3)),
    CONSTRAINT pk_stock PRIMARY KEY (warehouse_id, part_id),
    CONSTRAINT fk_stock_warehouse FOREIGN KEY (warehouse_id) REFERENCES warehouse (warehouse_id),
    CONSTRAINT fk_stock_part FOREIGN KEY (part_id) REFERENCES spare_part (part_id),
    CONSTRAINT ck_stock_qty CHECK (quantity >= 0),
    CONSTRAINT ck_stock_min_qty CHECK (min_quantity >= 0)
) ENGINE = InnoDB;

-- Журнал аудита остатков (заполняется триггерами; ссылок нет намеренно)
CREATE TABLE stock_audit (
    audit_id     BIGINT       NOT NULL AUTO_INCREMENT,
    warehouse_id SMALLINT     NOT NULL,
    part_id      INT          NOT NULL,
    changed_at   DATETIME(3)  NOT NULL DEFAULT (UTC_TIMESTAMP(3)),
    old_qty      INT          NULL,
    new_qty      INT          NULL,
    changed_by   VARCHAR(128) NOT NULL,
    CONSTRAINT pk_stock_audit PRIMARY KEY (audit_id)
) ENGINE = InnoDB;

CREATE TABLE part_compatibility (
    part_id           INT      NOT NULL,
    equipment_type_id SMALLINT NOT NULL,
    CONSTRAINT pk_part_compatibility PRIMARY KEY (part_id, equipment_type_id),
    CONSTRAINT fk_part_compat_part FOREIGN KEY (part_id) REFERENCES spare_part (part_id) ON DELETE CASCADE,
    CONSTRAINT fk_part_compat_equipment_type FOREIGN KEY (equipment_type_id) REFERENCES equipment_type (equipment_type_id)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- 10. Поставщики (5НФ) и закупки
-- ---------------------------------------------------------------------
CREATE TABLE supplier (
    supplier_id   INT          NOT NULL AUTO_INCREMENT,
    supplier_name VARCHAR(200) NOT NULL,
    inn           VARCHAR(12)  NOT NULL,
    email         VARCHAR(120) NULL,
    CONSTRAINT pk_supplier PRIMARY KEY (supplier_id),
    CONSTRAINT uq_supplier_name UNIQUE (supplier_name),
    CONSTRAINT uq_supplier_inn UNIQUE (inn),
    CONSTRAINT ck_supplier_inn CHECK (REGEXP_LIKE(inn, '^([0-9]{10}|[0-9]{12})$'))
) ENGINE = InnoDB;

CREATE TABLE supplier_part (
    supplier_id INT NOT NULL,
    part_id     INT NOT NULL,
    CONSTRAINT pk_supplier_part PRIMARY KEY (supplier_id, part_id),
    CONSTRAINT fk_supplier_part_supplier FOREIGN KEY (supplier_id) REFERENCES supplier (supplier_id),
    CONSTRAINT fk_supplier_part_part FOREIGN KEY (part_id) REFERENCES spare_part (part_id)
) ENGINE = InnoDB;

CREATE TABLE supplier_facility (
    supplier_id INT NOT NULL,
    facility_id INT NOT NULL,
    CONSTRAINT pk_supplier_facility PRIMARY KEY (supplier_id, facility_id),
    CONSTRAINT fk_supplier_facility_supplier FOREIGN KEY (supplier_id) REFERENCES supplier (supplier_id),
    CONSTRAINT fk_supplier_facility_facility FOREIGN KEY (facility_id) REFERENCES facility (facility_id)
) ENGINE = InnoDB;

CREATE TABLE part_facility (
    part_id     INT NOT NULL,
    facility_id INT NOT NULL,
    CONSTRAINT pk_part_facility PRIMARY KEY (part_id, facility_id),
    CONSTRAINT fk_part_facility_part FOREIGN KEY (part_id) REFERENCES spare_part (part_id),
    CONSTRAINT fk_part_facility_facility FOREIGN KEY (facility_id) REFERENCES facility (facility_id)
) ENGINE = InnoDB;

CREATE TABLE purchase_order (
    purchase_order_id INT         NOT NULL AUTO_INCREMENT,
    po_no             VARCHAR(20) NOT NULL,
    supplier_id       INT         NOT NULL,
    warehouse_id      SMALLINT    NOT NULL,
    ordered_at        TIMESTAMP   NOT NULL,
    po_status         VARCHAR(10) NOT NULL DEFAULT 'DRAFT',
    CONSTRAINT pk_purchase_order PRIMARY KEY (purchase_order_id),
    CONSTRAINT fk_po_supplier FOREIGN KEY (supplier_id) REFERENCES supplier (supplier_id),
    CONSTRAINT fk_po_warehouse FOREIGN KEY (warehouse_id) REFERENCES warehouse (warehouse_id),
    CONSTRAINT uq_purchase_order_no UNIQUE (po_no),
    CONSTRAINT ck_po_status CHECK (po_status IN ('DRAFT','SENT','RECEIVED','CANCELLED'))
) ENGINE = InnoDB;

CREATE TABLE purchase_order_line (
    purchase_order_id INT           NOT NULL,
    line_number       SMALLINT      NOT NULL,
    part_id           INT           NOT NULL,
    quantity          INT           NOT NULL,
    unit_price        DECIMAL(19,4) NOT NULL,
    CONSTRAINT pk_purchase_order_line PRIMARY KEY (purchase_order_id, line_number),
    CONSTRAINT fk_po_line_po FOREIGN KEY (purchase_order_id) REFERENCES purchase_order (purchase_order_id) ON DELETE CASCADE,
    CONSTRAINT fk_po_line_part FOREIGN KEY (part_id) REFERENCES spare_part (part_id),
    CONSTRAINT uq_po_line_part UNIQUE (purchase_order_id, part_id),
    CONSTRAINT ck_po_line_number CHECK (line_number > 0),
    CONSTRAINT ck_po_line_qty CHECK (quantity > 0),
    CONSTRAINT ck_po_line_price CHECK (unit_price >= 0)
) ENGINE = InnoDB;

-- Пользователь для pgloader. MySQL 8.4: pgloader 3.6 не умеет caching_sha2_password,
-- поэтому — mysql_native_password (в 8.4 включается параметром сервера, см. docker-compose.yml)
DROP USER IF EXISTS 'kipia'@'%';
CREATE USER 'kipia'@'%' IDENTIFIED WITH mysql_native_password BY 'Kipia_2026';
GRANT ALL PRIVILEGES ON kipia.* TO 'kipia'@'%';
