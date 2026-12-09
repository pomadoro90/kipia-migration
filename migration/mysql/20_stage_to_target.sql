-- Сгенерировано migration/common/stage_sql.py — не редактировать вручную.
-- stg_mysql (результат pgloader) -> kipia (выверенная схема).
\set ON_ERROR_STOP on
SET timezone = 'UTC';
SET client_min_messages = warning;
-- Триггеры (тревоги, аудит) и FK-триггеры на время переноса выключены
-- (migr.set_triggers); FK проверяются после переноса migr.check_foreign_keys().
\timing on
\echo == kipia.org_unit_type
INSERT INTO kipia.org_unit_type (unit_type_code, type_name) OVERRIDING SYSTEM VALUE
SELECT unit_type_code::text, type_name::text
  FROM stg_mysql.org_unit_type;
\echo == kipia.facility_type
INSERT INTO kipia.facility_type (facility_type_code, type_name) OVERRIDING SYSTEM VALUE
SELECT facility_type_code::text, type_name::text
  FROM stg_mysql.facility_type;
\echo == kipia.manufacturer
INSERT INTO kipia.manufacturer (manufacturer_id, manufacturer_name, country_code) OVERRIDING SYSTEM VALUE
SELECT manufacturer_id::bigint, manufacturer_name::text, country_code::text
  FROM stg_mysql.manufacturer;
\echo == kipia.meas_unit
INSERT INTO kipia.meas_unit (meas_unit_code, unit_name, quantity_name) OVERRIDING SYSTEM VALUE
SELECT meas_unit_code::text, unit_name::text, quantity_name::text
  FROM stg_mysql.meas_unit;
\echo == kipia.equipment_type
INSERT INTO kipia.equipment_type (equipment_type_id, type_code, type_name, equipment_class) OVERRIDING SYSTEM VALUE
SELECT equipment_type_id::bigint, type_code::text, type_name::text, equipment_class::text
  FROM stg_mysql.equipment_type;
\echo == kipia.equip_status
INSERT INTO kipia.equip_status (status_code, status_name) OVERRIDING SYSTEM VALUE
SELECT status_code::text, status_name::text
  FROM stg_mysql.equip_status;
\echo == kipia.maint_type
INSERT INTO kipia.maint_type (maint_type_code, type_name) OVERRIDING SYSTEM VALUE
SELECT maint_type_code::text, type_name::text
  FROM stg_mysql.maint_type;
\echo == kipia.org_unit
INSERT INTO kipia.org_unit (org_unit_id, parent_id, unit_type_code, unit_code, unit_name) OVERRIDING SYSTEM VALUE
SELECT org_unit_id::bigint, parent_id::bigint, unit_type_code::text, unit_code::text, unit_name::text
  FROM stg_mysql.org_unit;
\echo == kipia.facility
INSERT INTO kipia.facility (facility_id, org_unit_id, facility_type_code, facility_code, facility_name, latitude, longitude, commissioned_on) OVERRIDING SYSTEM VALUE
SELECT facility_id::bigint, org_unit_id::bigint, facility_type_code::text, facility_code::text, facility_name::text, latitude::numeric, longitude::numeric, commissioned_on::date
  FROM stg_mysql.facility;
\echo == kipia.equipment_model
INSERT INTO kipia.equipment_model (model_id, manufacturer_id, equipment_type_id, model_name, spec_json) OVERRIDING SYSTEM VALUE
SELECT model_id::bigint, manufacturer_id::bigint, equipment_type_id::bigint, model_name::text, spec_json::jsonb
  FROM stg_mysql.equipment_model;
\echo == kipia.sensor_model
INSERT INTO kipia.sensor_model (model_id, meas_unit_code, range_min, range_max, accuracy_class, calib_interval_months) OVERRIDING SYSTEM VALUE
SELECT model_id::bigint, meas_unit_code::text, range_min::double precision, range_max::double precision, accuracy_class::numeric, calib_interval_months::bigint
  FROM stg_mysql.sensor_model;
\echo == kipia.valve_model
INSERT INTO kipia.valve_model (model_id, dn, pn, drive_type) OVERRIDING SYSTEM VALUE
SELECT model_id::bigint, dn::bigint, pn::numeric, drive_type::text
  FROM stg_mysql.valve_model;
\echo == kipia.equipment
INSERT INTO kipia.equipment (equipment_id, model_id, serial_no, facility_id, installed_on, passport) OVERRIDING SYSTEM VALUE
SELECT equipment_id::bigint, model_id::bigint, serial_no::text, facility_id::bigint, installed_on::date, passport::xml
  FROM stg_mysql.equipment;
\echo == kipia.sensor
INSERT INTO kipia.sensor (equipment_id, tag, setpoint_low, setpoint_high) OVERRIDING SYSTEM VALUE
SELECT equipment_id::bigint, tag::text, setpoint_low::double precision, setpoint_high::double precision
  FROM stg_mysql.sensor;
\echo == kipia.valve
INSERT INTO kipia.valve (equipment_id, tag, normal_position) OVERRIDING SYSTEM VALUE
SELECT equipment_id::bigint, tag::text, normal_position::text
  FROM stg_mysql.valve;
\echo == kipia.equip_status_hist
INSERT INTO kipia.equip_status_hist (equipment_id, valid_from, status_code) OVERRIDING SYSTEM VALUE
SELECT equipment_id::bigint, valid_from::timestamp, status_code::text
  FROM stg_mysql.equip_status_hist;
\echo == kipia.measurement
INSERT INTO kipia.measurement (sensor_id, measured_at, meas_value, quality) OVERRIDING SYSTEM VALUE
SELECT sensor_id::bigint, measured_at::timestamp AT TIME ZONE 'UTC', meas_value::double precision, quality::text
  FROM stg_mysql.measurement;
\echo == kipia.alarm_event
INSERT INTO kipia.alarm_event (sensor_id, raised_at, alarm_kind, cleared_at) OVERRIDING SYSTEM VALUE
SELECT sensor_id::bigint, raised_at::timestamp AT TIME ZONE 'UTC', alarm_kind::text, cleared_at::timestamp AT TIME ZONE 'UTC'
  FROM stg_mysql.alarm_event;
\echo == kipia.maint_order
INSERT INTO kipia.maint_order (order_id, order_no, equipment_id, maint_type_code, planned_start, planned_duration, actual_start, actual_end, order_status, description) OVERRIDING SYSTEM VALUE
SELECT order_id::bigint, order_no::text, equipment_id::bigint, maint_type_code::text, planned_start::timestamp, planned_duration::interval, actual_start::timestamptz, actual_end::timestamptz, order_status::text, description::text
  FROM stg_mysql.maint_order;
\echo == kipia.maint_task
INSERT INTO kipia.maint_task (order_id, line_no, task_text, done_flag) OVERRIDING SYSTEM VALUE
SELECT order_id::bigint, line_no::bigint, task_text::text, (done_flag)::text IN ('1', 't', 'true')
  FROM stg_mysql.maint_task;
\echo == kipia.position
INSERT INTO kipia.position (position_id, position_name, grade) OVERRIDING SYSTEM VALUE
SELECT position_id::bigint, position_name::text, grade::bigint
  FROM stg_mysql.position;
\echo == kipia.qualification
INSERT INTO kipia.qualification (qualification_code, qualification_name) OVERRIDING SYSTEM VALUE
SELECT qualification_code::text, qualification_name::text
  FROM stg_mysql.qualification;
\echo == kipia.employee
INSERT INTO kipia.employee (employee_id, personnel_no, last_name, first_name, middle_name, birth_date, hire_date, position_id, org_unit_id, email, is_active) OVERRIDING SYSTEM VALUE
SELECT employee_id::text::uuid, personnel_no::text, last_name::text, first_name::text, middle_name::text, birth_date::date, hire_date::date, position_id::bigint, org_unit_id::bigint, email::text, (is_active)::text IN ('1', 't', 'true')
  FROM stg_mysql.employee;
\echo == kipia.employee_phone
INSERT INTO kipia.employee_phone (employee_id, phone_no, phone_kind) OVERRIDING SYSTEM VALUE
SELECT employee_id::text::uuid, phone_no::text, phone_kind::text
  FROM stg_mysql.employee_phone;
\echo == kipia.employee_qualification
INSERT INTO kipia.employee_qualification (employee_id, qualification_code, issued_on, expires_on, certificate_no) OVERRIDING SYSTEM VALUE
SELECT employee_id::text::uuid, qualification_code::text, issued_on::date, expires_on::date, certificate_no::text
  FROM stg_mysql.employee_qualification;
\echo == kipia.employee_absence
INSERT INTO kipia.employee_absence (absence_id, employee_id, starts_at, ends_at, reason) OVERRIDING SYSTEM VALUE
SELECT absence_id::bigint, employee_id::text::uuid, starts_at::timestamp, ends_at::timestamp, reason::text
  FROM stg_mysql.employee_absence;
\echo == kipia.calibration
INSERT INTO kipia.calibration (calibration_id, sensor_id, calibrated_on, result, max_error_pct, certificate_no, certificate_scan, performed_by) OVERRIDING SYSTEM VALUE
SELECT calibration_id::bigint, sensor_id::bigint, calibrated_on::date, result::text, max_error_pct::numeric, certificate_no::text, certificate_scan::bytea, performed_by::text::uuid
  FROM stg_mysql.calibration;
\echo == kipia.maint_assignment
INSERT INTO kipia.maint_assignment (order_id, employee_id, assignment_role) OVERRIDING SYSTEM VALUE
SELECT order_id::bigint, employee_id::text::uuid, assignment_role::text
  FROM stg_mysql.maint_assignment;
\echo == kipia.warehouse
INSERT INTO kipia.warehouse (warehouse_id, warehouse_code, warehouse_name, facility_id) OVERRIDING SYSTEM VALUE
SELECT warehouse_id::bigint, warehouse_code::text, warehouse_name::text, facility_id::bigint
  FROM stg_mysql.warehouse;
\echo == kipia.part_category
INSERT INTO kipia.part_category (category_id, category_node, category_name) OVERRIDING SYSTEM VALUE
SELECT category_id::bigint, migr.hierarchyid_to_ltree(category_node::text), category_name::text
  FROM stg_mysql.part_category;
\echo == kipia.spare_part
INSERT INTO kipia.spare_part (part_id, part_no, part_name, category_id, specs, photo) OVERRIDING SYSTEM VALUE
SELECT part_id::bigint, part_no::text, part_name::text, category_id::bigint, specs::jsonb, photo::bytea
  FROM stg_mysql.spare_part;
\echo == kipia.stock
INSERT INTO kipia.stock (warehouse_id, part_id, quantity, min_quantity, updated_at) OVERRIDING SYSTEM VALUE
SELECT warehouse_id::bigint, part_id::bigint, quantity::bigint, min_quantity::bigint, updated_at::timestamp
  FROM stg_mysql.stock;
\echo == kipia.part_compatibility
INSERT INTO kipia.part_compatibility (part_id, equipment_type_id) OVERRIDING SYSTEM VALUE
SELECT part_id::bigint, equipment_type_id::bigint
  FROM stg_mysql.part_compatibility;
\echo == kipia.supplier
INSERT INTO kipia.supplier (supplier_id, supplier_name, inn, email) OVERRIDING SYSTEM VALUE
SELECT supplier_id::bigint, supplier_name::text, inn::text, email::text
  FROM stg_mysql.supplier;
\echo == kipia.supplier_part
INSERT INTO kipia.supplier_part (supplier_id, part_id) OVERRIDING SYSTEM VALUE
SELECT supplier_id::bigint, part_id::bigint
  FROM stg_mysql.supplier_part;
\echo == kipia.supplier_facility
INSERT INTO kipia.supplier_facility (supplier_id, facility_id) OVERRIDING SYSTEM VALUE
SELECT supplier_id::bigint, facility_id::bigint
  FROM stg_mysql.supplier_facility;
\echo == kipia.part_facility
INSERT INTO kipia.part_facility (part_id, facility_id) OVERRIDING SYSTEM VALUE
SELECT part_id::bigint, facility_id::bigint
  FROM stg_mysql.part_facility;
\echo == kipia.purchase_order
INSERT INTO kipia.purchase_order (purchase_order_id, po_no, supplier_id, warehouse_id, ordered_at, po_status) OVERRIDING SYSTEM VALUE
SELECT purchase_order_id::bigint, po_no::text, supplier_id::bigint, warehouse_id::bigint, ordered_at::timestamptz, po_status::text
  FROM stg_mysql.purchase_order;
\echo == kipia.purchase_order_line
INSERT INTO kipia.purchase_order_line (purchase_order_id, line_number, part_id, quantity, unit_price) OVERRIDING SYSTEM VALUE
SELECT purchase_order_id::bigint, line_number::bigint, part_id::bigint, quantity::bigint, unit_price::numeric
  FROM stg_mysql.purchase_order_line;
\timing off
-- staging больше не нужен
DROP SCHEMA stg_mysql CASCADE;
