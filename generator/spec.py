"""
Единая логическая модель «КИПиА газотранспортного предприятия»: 41 таблица.

Одна и та же модель (те же отношения, ключи и данные) реализована в трёх
исходных СУБД — каждая в своём «родном» стиле — и переносится в PostgreSQL:

  СУБД         | где живёт                  | имена
  -------------|----------------------------|-------------------------------
  Oracle       | схема (пользователь) KIPIA | EMPLOYEE_ABSENCE / STARTS_AT
  MySQL        | база kipia                 | employee_absence / starts_at
  MS SQL       | база Kipia, схема dbo      | EmployeeAbsence / StartsAt
  PostgreSQL   | базы kipia_oracle,         | kipia.employee_absence /
               | kipia_mysql, kipia_mssql   | starts_at
               | (схема kipia в каждой)     |

Файл используется генератором (порядок столбцов, форматы файлов загрузки),
переносом через staging (pgloader -> kipia), единым загрузчиком и валидатором.

Виды (kind) значений и их физические типы:
  kind      Oracle                    MySQL          MS SQL             PostgreSQL
  int       NUMBER(p)                 INT/SMALLINT   int/smallint       integer/smallint
  num       NUMBER(p,s)               DECIMAL(p,s)   decimal(p,s)       numeric(p,s)
  float     BINARY_DOUBLE             DOUBLE         float              double precision
  money     NUMBER(19,4)              DECIMAL(19,4)  money              numeric(19,4)
  str/char  VARCHAR2/CHAR             VARCHAR/CHAR   nvarchar/char      varchar/char
  bool      NUMBER(1) CHECK 0/1       TINYINT(1)     bit                boolean
  uuid      VARCHAR2(36) CHECK        CHAR(36) CHECK uniqueidentifier   uuid
  d         DATE (время 00:00)        DATE           date               date
  ts        DATE / TIMESTAMP(0)       DATETIME       datetime2(0)       timestamp(0)
  ts_utc    TIMESTAMP(0), UTC         DATETIME, UTC  datetime2(0), UTC  timestamptz(0)
  tstz      TIMESTAMP WITH TIME ZONE  TIMESTAMP      datetimeoffset(0)  timestamptz(0)
  interval  INTERVAL DAY TO SECOND    TIME           int (минуты)       interval
  json      CLOB IS JSON              JSON           nvarchar(max)      jsonb
  xml       XMLTYPE                   LONGTEXT       xml                xml
  clob      CLOB                      TEXT           nvarchar(max)      text
  blobhex   BLOB                      LONGBLOB       varbinary(max)     bytea
  hier      VARCHAR2 путь '/1/2/'     VARCHAR путь   hierarchyid        ltree
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field


def camel(snake: str) -> str:
    """employee_absence -> EmployeeAbsence (имена MS SQL)."""
    return "".join(p[:1].upper() + p[1:] for p in snake.split("_"))


@dataclass
class C:
    name: str          # имя в Oracle (в верхнем регистре), MySQL и PostgreSQL
    kind: str

    @property
    def ms(self) -> str:
        return camel(self.name)


@dataclass
class T:
    name: str                  # имя таблицы в MySQL и PostgreSQL (схема kipia)
    area: str                  # 'A' — оборудование и измерения, 'B' — персонал и склад
    pk: list[str]              # столбцы первичного ключа (ключ сортировки при сверке)
    cols: list[C]
    identity: bool = False     # ключ генерируется СУБД (IDENTITY / AUTO_INCREMENT)
    log: bool = False          # журнал, заполняется только кодом (данные не генерируются)

    @property
    def pg_name(self) -> str:
        return f"kipia.{self.name}"

    @property
    def ora_name(self) -> str:
        return self.name.upper()

    @property
    def my_name(self) -> str:
        return self.name

    @property
    def ms(self) -> str:
        return camel(self.name)

    @property
    def ms_name(self) -> str:
        return f"dbo.[{self.ms}]"


A = "A"
B = "B"

TABLES: list[T] = [
    # ------------------------------------------------- оборудование и измерения
    T("org_unit_type", A, ["unit_type_code"], [C("unit_type_code", "char"), C("type_name", "str")]),
    T("facility_type", A, ["facility_type_code"], [C("facility_type_code", "char"), C("type_name", "str")]),
    T("manufacturer", A, ["manufacturer_id"],
      [C("manufacturer_id", "int"), C("manufacturer_name", "str"), C("country_code", "char")], identity=True),
    T("meas_unit", A, ["meas_unit_code"], [C("meas_unit_code", "str"), C("unit_name", "str"), C("quantity_name", "str")]),
    T("equipment_type", A, ["equipment_type_id"],
      [C("equipment_type_id", "int"), C("type_code", "str"), C("type_name", "str"), C("equipment_class", "char")],
      identity=True),
    T("equip_status", A, ["status_code"], [C("status_code", "str"), C("status_name", "str")]),
    T("maint_type", A, ["maint_type_code"], [C("maint_type_code", "str"), C("type_name", "str")]),
    T("org_unit", A, ["org_unit_id"],
      [C("org_unit_id", "int"), C("parent_id", "int"), C("unit_type_code", "char"),
       C("unit_code", "str"), C("unit_name", "str")], identity=True),
    T("facility", A, ["facility_id"],
      [C("facility_id", "int"), C("org_unit_id", "int"), C("facility_type_code", "char"),
       C("facility_code", "str"), C("facility_name", "str"), C("latitude", "num"),
       C("longitude", "num"), C("commissioned_on", "d")], identity=True),
    T("equipment_model", A, ["model_id"],
      [C("model_id", "int"), C("manufacturer_id", "int"), C("equipment_type_id", "int"),
       C("model_name", "str"), C("spec_json", "json")], identity=True),
    T("sensor_model", A, ["model_id"],
      [C("model_id", "int"), C("meas_unit_code", "str"), C("range_min", "float"), C("range_max", "float"),
       C("accuracy_class", "num"), C("calib_interval_months", "int")]),
    T("valve_model", A, ["model_id"],
      [C("model_id", "int"), C("dn", "int"), C("pn", "num"), C("drive_type", "str")]),
    T("equipment", A, ["equipment_id"],
      [C("equipment_id", "int"), C("model_id", "int"), C("serial_no", "str"), C("facility_id", "int"),
       C("installed_on", "d"), C("passport", "xml")], identity=True),
    T("sensor", A, ["equipment_id"],
      [C("equipment_id", "int"), C("tag", "str"), C("setpoint_low", "float"), C("setpoint_high", "float")]),
    T("valve", A, ["equipment_id"],
      [C("equipment_id", "int"), C("tag", "str"), C("normal_position", "char")]),
    T("equip_status_hist", A, ["equipment_id", "valid_from"],
      [C("equipment_id", "int"), C("valid_from", "ts"), C("status_code", "str")]),
    T("measurement", A, ["sensor_id", "measured_at"],
      [C("sensor_id", "int"), C("measured_at", "ts_utc"), C("meas_value", "float"), C("quality", "char")]),
    T("alarm_event", A, ["sensor_id", "raised_at"],
      [C("sensor_id", "int"), C("raised_at", "ts_utc"), C("alarm_kind", "char"), C("cleared_at", "ts_utc")]),
    T("maint_order", A, ["order_id"],
      [C("order_id", "int"), C("order_no", "str"), C("equipment_id", "int"), C("maint_type_code", "str"),
       C("planned_start", "ts"), C("planned_duration", "interval"), C("actual_start", "tstz"),
       C("actual_end", "tstz"), C("order_status", "str"), C("description", "clob")], identity=True),
    T("maint_task", A, ["order_id", "line_no"],
      [C("order_id", "int"), C("line_no", "int"), C("task_text", "str"), C("done_flag", "bool")]),
    T("error_log", A, ["log_id"],
      [C("log_id", "int"), C("logged_at", "ts"), C("source_name", "str"), C("message", "str")],
      identity=True, log=True),

    # ------------------------------------------------- персонал и склад
    T("position", B, ["position_id"],
      [C("position_id", "int"), C("position_name", "str"), C("grade", "int")], identity=True),
    T("qualification", B, ["qualification_code"],
      [C("qualification_code", "str"), C("qualification_name", "str")]),
    T("employee", B, ["employee_id"],
      [C("employee_id", "uuid"), C("personnel_no", "char"), C("last_name", "str"), C("first_name", "str"),
       C("middle_name", "str"), C("birth_date", "d"), C("hire_date", "d"), C("position_id", "int"),
       C("org_unit_id", "int"), C("email", "str"), C("is_active", "bool")]),
    T("employee_phone", B, ["employee_id", "phone_no"],
      [C("employee_id", "uuid"), C("phone_no", "str"), C("phone_kind", "char")]),
    T("employee_qualification", B, ["employee_id", "qualification_code", "issued_on"],
      [C("employee_id", "uuid"), C("qualification_code", "str"), C("issued_on", "d"), C("expires_on", "d"),
       C("certificate_no", "str")]),
    T("employee_absence", B, ["absence_id"],
      [C("absence_id", "int"), C("employee_id", "uuid"), C("starts_at", "ts"), C("ends_at", "ts"),
       C("reason", "str")], identity=True),
    T("calibration", A, ["calibration_id"],
      [C("calibration_id", "int"), C("sensor_id", "int"), C("calibrated_on", "d"), C("result", "char"),
       C("max_error_pct", "num"), C("certificate_no", "str"), C("certificate_scan", "blobhex"),
       C("performed_by", "uuid")], identity=True),
    T("maint_assignment", B, ["order_id", "employee_id"],
      [C("order_id", "int"), C("employee_id", "uuid"), C("assignment_role", "str")]),
    T("warehouse", B, ["warehouse_id"],
      [C("warehouse_id", "int"), C("warehouse_code", "str"), C("warehouse_name", "str"), C("facility_id", "int")],
      identity=True),
    T("part_category", B, ["category_id"],
      [C("category_id", "int"), C("category_node", "hier"), C("category_name", "str")], identity=True),
    T("spare_part", B, ["part_id"],
      [C("part_id", "int"), C("part_no", "str"), C("part_name", "str"), C("category_id", "int"),
       C("specs", "json"), C("photo", "blobhex")], identity=True),
    T("stock", B, ["warehouse_id", "part_id"],
      [C("warehouse_id", "int"), C("part_id", "int"), C("quantity", "int"), C("min_quantity", "int"),
       C("updated_at", "ts")]),
    T("stock_audit", B, ["audit_id"],
      [C("audit_id", "int"), C("warehouse_id", "int"), C("part_id", "int"), C("changed_at", "ts"),
       C("old_qty", "int"), C("new_qty", "int"), C("changed_by", "str")], identity=True, log=True),
    T("part_compatibility", B, ["part_id", "equipment_type_id"],
      [C("part_id", "int"), C("equipment_type_id", "int")]),
    T("supplier", B, ["supplier_id"],
      [C("supplier_id", "int"), C("supplier_name", "str"), C("inn", "str"), C("email", "str")], identity=True),
    T("supplier_part", B, ["supplier_id", "part_id"], [C("supplier_id", "int"), C("part_id", "int")]),
    T("supplier_facility", B, ["supplier_id", "facility_id"], [C("supplier_id", "int"), C("facility_id", "int")]),
    T("part_facility", B, ["part_id", "facility_id"], [C("part_id", "int"), C("facility_id", "int")]),
    T("purchase_order", B, ["purchase_order_id"],
      [C("purchase_order_id", "int"), C("po_no", "str"), C("supplier_id", "int"), C("warehouse_id", "int"),
       C("ordered_at", "tstz"), C("po_status", "str")], identity=True),
    T("purchase_order_line", B, ["purchase_order_id", "line_number"],
      [C("purchase_order_id", "int"), C("line_number", "int"), C("part_id", "int"), C("quantity", "int"),
       C("unit_price", "money")]),
]

BY_NAME = {t.name: t for t in TABLES}
assert len(TABLES) == 41, len(TABLES)

# Порядок загрузки «родитель раньше потомка» — нужен там, где внешние ключи
# нельзя отключить на время загрузки. TABLES уже упорядочен так.
DATA_TABLES = [t for t in TABLES if not t.log]

SOURCES = {
    "oracle": "Oracle Database 23ai Free",
    "mysql": "MySQL 8.0",
    "mssql": "SQL Server 2022",
}
TARGET_DB = {s: f"kipia_{s}" for s in SOURCES}


def tables(area: str | None = None) -> list[T]:
    return [t for t in TABLES if area is None or t.area == area]


def snake(name: str) -> str:
    """EmployeeAbsence -> employee_absence (обратно к именам модели)."""
    return re.sub(r"(?<=[a-z0-9])([A-Z])", r"_\1", name).lower()
