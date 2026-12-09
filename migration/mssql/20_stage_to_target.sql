-- Сгенерировано migration/common/stage_sql.py — не редактировать вручную.
-- stg_mssql (результат pgloader) -> kipia (выверенная схема).
\set ON_ERROR_STOP on
SET timezone = 'UTC';
SET client_min_messages = warning;
-- Триггеры (тревоги, аудит) и FK-триггеры на время переноса выключены
-- (migr.set_triggers); FK проверяются после переноса migr.check_foreign_keys().
\timing on
\echo == kipia.org_unit_type
INSERT INTO kipia.org_unit_type (unit_type_code, type_name) OVERRIDING SYSTEM VALUE
SELECT unittypecode::text, typename::text
  FROM stg_mssql.orgunittype;
\echo == kipia.facility_type
INSERT INTO kipia.facility_type (facility_type_code, type_name) OVERRIDING SYSTEM VALUE
SELECT facilitytypecode::text, typename::text
  FROM stg_mssql.facilitytype;
\echo == kipia.manufacturer
INSERT INTO kipia.manufacturer (manufacturer_id, manufacturer_name, country_code) OVERRIDING SYSTEM VALUE
SELECT manufacturerid::bigint, manufacturername::text, countrycode::text
  FROM stg_mssql.manufacturer;
\echo == kipia.meas_unit
INSERT INTO kipia.meas_unit (meas_unit_code, unit_name, quantity_name) OVERRIDING SYSTEM VALUE
SELECT measunitcode::text, unitname::text, quantityname::text
  FROM stg_mssql.measunit;
\echo == kipia.equipment_type
INSERT INTO kipia.equipment_type (equipment_type_id, type_code, type_name, equipment_class) OVERRIDING SYSTEM VALUE
SELECT equipmenttypeid::bigint, typecode::text, typename::text, equipmentclass::text
  FROM stg_mssql.equipmenttype;
\echo == kipia.equip_status
INSERT INTO kipia.equip_status (status_code, status_name) OVERRIDING SYSTEM VALUE
SELECT statuscode::text, statusname::text
  FROM stg_mssql.equipstatus;
\echo == kipia.maint_type
INSERT INTO kipia.maint_type (maint_type_code, type_name) OVERRIDING SYSTEM VALUE
SELECT mainttypecode::text, typename::text
  FROM stg_mssql.mainttype;
\echo == kipia.org_unit
INSERT INTO kipia.org_unit (org_unit_id, parent_id, unit_type_code, unit_code, unit_name) OVERRIDING SYSTEM VALUE
SELECT orgunitid::bigint, parentid::bigint, unittypecode::text, unitcode::text, unitname::text
  FROM stg_mssql.orgunit;
\echo == kipia.equipment_model
INSERT INTO kipia.equipment_model (model_id, manufacturer_id, equipment_type_id, model_name, spec_json) OVERRIDING SYSTEM VALUE
SELECT modelid::bigint, manufacturerid::bigint, equipmenttypeid::bigint, modelname::text, specjson::jsonb
  FROM stg_mssql.equipmentmodel;
\echo == kipia.sensor_model
INSERT INTO kipia.sensor_model (model_id, meas_unit_code, range_min, range_max, accuracy_class, calib_interval_months) OVERRIDING SYSTEM VALUE
SELECT modelid::bigint, measunitcode::text, rangemin::double precision, rangemax::double precision, accuracyclass::numeric, calibintervalmonths::bigint
  FROM stg_mssql.sensormodel;
\echo == kipia.valve_model
INSERT INTO kipia.valve_model (model_id, dn, pn, drive_type) OVERRIDING SYSTEM VALUE
SELECT modelid::bigint, dn::bigint, pn::numeric, drivetype::text
  FROM stg_mssql.valvemodel;
\echo == kipia.equipment
INSERT INTO kipia.equipment (equipment_id, model_id, serial_no, facility_id, installed_on, passport) OVERRIDING SYSTEM VALUE
SELECT equipmentid::bigint, modelid::bigint, serialno::text, facilityid::bigint, installedon::date, passport::xml
  FROM stg_mssql.equipment;
\echo == kipia.sensor
INSERT INTO kipia.sensor (equipment_id, tag, setpoint_low, setpoint_high) OVERRIDING SYSTEM VALUE
SELECT equipmentid::bigint, tag::text, setpointlow::double precision, setpointhigh::double precision
  FROM stg_mssql.sensor;
\echo == kipia.valve
INSERT INTO kipia.valve (equipment_id, tag, normal_position) OVERRIDING SYSTEM VALUE
SELECT equipmentid::bigint, tag::text, normalposition::text
  FROM stg_mssql.valve;
\echo == kipia.equip_status_hist
INSERT INTO kipia.equip_status_hist (equipment_id, valid_from, status_code) OVERRIDING SYSTEM VALUE
SELECT equipmentid::bigint, validfrom::timestamp, statuscode::text
  FROM stg_mssql.equipstatushist;
\echo == kipia.measurement
INSERT INTO kipia.measurement (sensor_id, measured_at, meas_value, quality) OVERRIDING SYSTEM VALUE
SELECT sensorid::bigint, measuredat::timestamp AT TIME ZONE 'UTC', measvalue::double precision, quality::text
  FROM stg_mssql.measurement;
\echo == kipia.alarm_event
INSERT INTO kipia.alarm_event (sensor_id, raised_at, alarm_kind, cleared_at) OVERRIDING SYSTEM VALUE
SELECT sensorid::bigint, raisedat::timestamp AT TIME ZONE 'UTC', alarmkind::text, clearedat::timestamp AT TIME ZONE 'UTC'
  FROM stg_mssql.alarmevent;
\echo == kipia.maint_order
INSERT INTO kipia.maint_order (order_id, order_no, equipment_id, maint_type_code, planned_start, planned_duration, actual_start, actual_end, order_status, description) OVERRIDING SYSTEM VALUE
SELECT orderid::bigint, orderno::text, equipmentid::bigint, mainttypecode::text, plannedstart::timestamp, make_interval(mins => plannedduration::int), actualstart::timestamptz, actualend::timestamptz, orderstatus::text, description::text
  FROM stg_mssql.maintorder;
\echo == kipia.maint_task
INSERT INTO kipia.maint_task (order_id, line_no, task_text, done_flag) OVERRIDING SYSTEM VALUE
SELECT orderid::bigint, lineno::bigint, tasktext::text, (doneflag)::text IN ('1', 't', 'true')
  FROM stg_mssql.mainttask;
\echo == kipia.position
INSERT INTO kipia.position (position_id, position_name, grade) OVERRIDING SYSTEM VALUE
SELECT positionid::bigint, positionname::text, grade::bigint
  FROM stg_mssql.position;
\echo == kipia.qualification
INSERT INTO kipia.qualification (qualification_code, qualification_name) OVERRIDING SYSTEM VALUE
SELECT qualificationcode::text, qualificationname::text
  FROM stg_mssql.qualification;
\echo == kipia.employee
INSERT INTO kipia.employee (employee_id, personnel_no, last_name, first_name, middle_name, birth_date, hire_date, position_id, org_unit_id, email, is_active) OVERRIDING SYSTEM VALUE
SELECT employeeid::text::uuid, personnelno::text, lastname::text, firstname::text, middlename::text, birthdate::date, hiredate::date, positionid::bigint, orgunitid::bigint, email::text, (isactive)::text IN ('1', 't', 'true')
  FROM stg_mssql.employee;
\echo == kipia.employee_phone
INSERT INTO kipia.employee_phone (employee_id, phone_no, phone_kind) OVERRIDING SYSTEM VALUE
SELECT employeeid::text::uuid, phoneno::text, phonekind::text
  FROM stg_mssql.employeephone;
\echo == kipia.employee_qualification
INSERT INTO kipia.employee_qualification (employee_id, qualification_code, issued_on, expires_on, certificate_no) OVERRIDING SYSTEM VALUE
SELECT employeeid::text::uuid, qualificationcode::text, issuedon::date, expireson::date, certificateno::text
  FROM stg_mssql.employeequalification;
\echo == kipia.employee_absence
INSERT INTO kipia.employee_absence (absence_id, employee_id, starts_at, ends_at, reason) OVERRIDING SYSTEM VALUE
SELECT absenceid::bigint, employeeid::text::uuid, startsat::timestamp, endsat::timestamp, reason::text
  FROM stg_mssql.employeeabsence;
\echo == kipia.calibration
INSERT INTO kipia.calibration (calibration_id, sensor_id, calibrated_on, result, max_error_pct, certificate_no, certificate_scan, performed_by) OVERRIDING SYSTEM VALUE
SELECT calibrationid::bigint, sensorid::bigint, calibratedon::date, result::text, maxerrorpct::numeric, certificateno::text, certificatescan::bytea, performedby::text::uuid
  FROM stg_mssql.calibration;
\echo == kipia.maint_assignment
INSERT INTO kipia.maint_assignment (order_id, employee_id, assignment_role) OVERRIDING SYSTEM VALUE
SELECT orderid::bigint, employeeid::text::uuid, assignmentrole::text
  FROM stg_mssql.maintassignment;
\echo == kipia.warehouse
INSERT INTO kipia.warehouse (warehouse_id, warehouse_code, warehouse_name, facility_id) OVERRIDING SYSTEM VALUE
SELECT warehouseid::bigint, warehousecode::text, warehousename::text, facilityid::bigint
  FROM stg_mssql.warehouse;
\echo == kipia.spare_part
INSERT INTO kipia.spare_part (part_id, part_no, part_name, category_id, specs, photo) OVERRIDING SYSTEM VALUE
SELECT partid::bigint, partno::text, partname::text, categoryid::bigint, specs::jsonb, photo::bytea
  FROM stg_mssql.sparepart;
\echo == kipia.stock
INSERT INTO kipia.stock (warehouse_id, part_id, quantity, min_quantity, updated_at) OVERRIDING SYSTEM VALUE
SELECT warehouseid::bigint, partid::bigint, quantity::bigint, minquantity::bigint, updatedat::timestamp
  FROM stg_mssql.stock;
\echo == kipia.part_compatibility
INSERT INTO kipia.part_compatibility (part_id, equipment_type_id) OVERRIDING SYSTEM VALUE
SELECT partid::bigint, equipmenttypeid::bigint
  FROM stg_mssql.partcompatibility;
\echo == kipia.supplier
INSERT INTO kipia.supplier (supplier_id, supplier_name, inn, email) OVERRIDING SYSTEM VALUE
SELECT supplierid::bigint, suppliername::text, inn::text, email::text
  FROM stg_mssql.supplier;
\echo == kipia.supplier_part
INSERT INTO kipia.supplier_part (supplier_id, part_id) OVERRIDING SYSTEM VALUE
SELECT supplierid::bigint, partid::bigint
  FROM stg_mssql.supplierpart;
\echo == kipia.supplier_facility
INSERT INTO kipia.supplier_facility (supplier_id, facility_id) OVERRIDING SYSTEM VALUE
SELECT supplierid::bigint, facilityid::bigint
  FROM stg_mssql.supplierfacility;
\echo == kipia.part_facility
INSERT INTO kipia.part_facility (part_id, facility_id) OVERRIDING SYSTEM VALUE
SELECT partid::bigint, facilityid::bigint
  FROM stg_mssql.partfacility;
\echo == kipia.purchase_order
INSERT INTO kipia.purchase_order (purchase_order_id, po_no, supplier_id, warehouse_id, ordered_at, po_status) OVERRIDING SYSTEM VALUE
SELECT purchaseorderid::bigint, pono::text, supplierid::bigint, warehouseid::bigint, orderedat::timestamptz, postatus::text
  FROM stg_mssql.purchaseorder;
\echo == kipia.purchase_order_line
INSERT INTO kipia.purchase_order_line (purchase_order_id, line_number, part_id, quantity, unit_price) OVERRIDING SYSTEM VALUE
SELECT purchaseorderid::bigint, linenumber::bigint, partid::bigint, quantity::bigint, unitprice::numeric
  FROM stg_mssql.purchaseorderline;
\timing off
-- staging больше не нужен
DROP SCHEMA stg_mssql CASCADE;
