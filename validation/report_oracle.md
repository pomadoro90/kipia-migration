# Валидация миграции Oracle Database 23ai Free -> PostgreSQL

Источник: Oracle Database 23ai Free; цель: kipia_oracle (PostgreSQL 18.7 (Debian 18.7-1.pgdg13+5)); время: 2026-12-10 16:43

**Итог:** counts: OK, checksums: OK, keys: OK

## Число строк

| таблица | источник | цель | совпадает |
|---|---:|---:|:---:|
| kipia.org_unit_type | 4 | 4 | ✓ |
| kipia.facility_type | 4 | 4 | ✓ |
| kipia.manufacturer | 18 | 18 | ✓ |
| kipia.meas_unit | 6 | 6 | ✓ |
| kipia.equipment_type | 11 | 11 | ✓ |
| kipia.equip_status | 4 | 4 | ✓ |
| kipia.maint_type | 5 | 5 | ✓ |
| kipia.org_unit | 41 | 41 | ✓ |
| kipia.facility | 60 | 60 | ✓ |
| kipia.equipment_model | 39 | 39 | ✓ |
| kipia.sensor_model | 24 | 24 | ✓ |
| kipia.valve_model | 10 | 10 | ✓ |
| kipia.equipment | 1208 | 1208 | ✓ |
| kipia.sensor | 560 | 560 | ✓ |
| kipia.valve | 520 | 520 | ✓ |
| kipia.equip_status_hist | 1828 | 1828 | ✓ |
| kipia.measurement | 101920 | 101920 | ✓ |
| kipia.alarm_event | 2832 | 2832 | ✓ |
| kipia.maint_order | 2548 | 2548 | ✓ |
| kipia.maint_task | 10253 | 10253 | ✓ |
| kipia.error_log | 0 | 0 | ✓ |
| kipia.position | 14 | 14 | ✓ |
| kipia.qualification | 10 | 10 | ✓ |
| kipia.employee | 420 | 420 | ✓ |
| kipia.employee_phone | 668 | 668 | ✓ |
| kipia.employee_qualification | 4409 | 4409 | ✓ |
| kipia.employee_absence | 1689 | 1689 | ✓ |
| kipia.calibration | 2101 | 2101 | ✓ |
| kipia.maint_assignment | 5348 | 5348 | ✓ |
| kipia.warehouse | 9 | 9 | ✓ |
| kipia.part_category | 16 | 16 | ✓ |
| kipia.spare_part | 600 | 600 | ✓ |
| kipia.stock | 2040 | 2040 | ✓ |
| kipia.stock_audit | 0 | 0 | ✓ |
| kipia.part_compatibility | 1047 | 1047 | ✓ |
| kipia.supplier | 40 | 40 | ✓ |
| kipia.supplier_part | 2030 | 2030 | ✓ |
| kipia.supplier_facility | 291 | 291 | ✓ |
| kipia.part_facility | 2934 | 2934 | ✓ |
| kipia.purchase_order | 900 | 900 | ✓ |
| kipia.purchase_order_line | 3235 | 3235 | ✓ |

## Контрольные суммы содержимого

| таблица | строк | md5-сумма источника | md5-сумма цели | совпадает |
|---|---:|---|---|:---:|
| kipia.org_unit_type | 4 | `56746e0b04302da3` | `56746e0b04302da3` | ✓ |
| kipia.facility_type | 4 | `7effe3772b89d130` | `7effe3772b89d130` | ✓ |
| kipia.manufacturer | 18 | `6796aefd04190589` | `6796aefd04190589` | ✓ |
| kipia.meas_unit | 6 | `33010ac9932faa87` | `33010ac9932faa87` | ✓ |
| kipia.equipment_type | 11 | `5db6835ebbc2c842` | `5db6835ebbc2c842` | ✓ |
| kipia.equip_status | 4 | `71afee73b25bbb01` | `71afee73b25bbb01` | ✓ |
| kipia.maint_type | 5 | `9ec482b5c667befc` | `9ec482b5c667befc` | ✓ |
| kipia.org_unit | 41 | `edbefa857d03256c` | `edbefa857d03256c` | ✓ |
| kipia.facility | 60 | `b5f1b4fba6d99f3a` | `b5f1b4fba6d99f3a` | ✓ |
| kipia.equipment_model | 39 | `dae7cfe4bcec8bee` | `dae7cfe4bcec8bee` | ✓ |
| kipia.sensor_model | 24 | `6b4ed14b84aec6a2` | `6b4ed14b84aec6a2` | ✓ |
| kipia.valve_model | 10 | `dbbeb8303b35d688` | `dbbeb8303b35d688` | ✓ |
| kipia.equipment | 1208 | `20d2e8c94ed9aeaf` | `20d2e8c94ed9aeaf` | ✓ |
| kipia.sensor | 560 | `bfaa2294e32c6fad` | `bfaa2294e32c6fad` | ✓ |
| kipia.valve | 520 | `2d822eaa0cace471` | `2d822eaa0cace471` | ✓ |
| kipia.equip_status_hist | 1828 | `7f96a0eea124ad6f` | `7f96a0eea124ad6f` | ✓ |
| kipia.measurement | 101920 | `a098c352e62fed85` | `a098c352e62fed85` | ✓ |
| kipia.alarm_event | 2832 | `5af9a16d23726e6b` | `5af9a16d23726e6b` | ✓ |
| kipia.maint_order | 2548 | `64d9fc224a63a3b5` | `64d9fc224a63a3b5` | ✓ |
| kipia.maint_task | 10253 | `797da616f3dbed55` | `797da616f3dbed55` | ✓ |
| kipia.error_log | 0 | `0000000000000000` | `0000000000000000` | ✓ |
| kipia.position | 14 | `adc012412e754718` | `adc012412e754718` | ✓ |
| kipia.qualification | 10 | `261a2094fed303db` | `261a2094fed303db` | ✓ |
| kipia.employee | 420 | `ef678c10adb064ab` | `ef678c10adb064ab` | ✓ |
| kipia.employee_phone | 668 | `0ac6a78750c70a55` | `0ac6a78750c70a55` | ✓ |
| kipia.employee_qualification | 4409 | `ca8d57bf56934727` | `ca8d57bf56934727` | ✓ |
| kipia.employee_absence | 1689 | `068a0d518df20079` | `068a0d518df20079` | ✓ |
| kipia.calibration | 2101 | `4fd3a75c3a7163ab` | `4fd3a75c3a7163ab` | ✓ |
| kipia.maint_assignment | 5348 | `a7e6b463dc7a2bec` | `a7e6b463dc7a2bec` | ✓ |
| kipia.warehouse | 9 | `1218dd44ade840f0` | `1218dd44ade840f0` | ✓ |
| kipia.part_category | 16 | `7c3d0f7b1de0022b` | `7c3d0f7b1de0022b` | ✓ |
| kipia.spare_part | 600 | `077e059d1a4f4b07` | `077e059d1a4f4b07` | ✓ |
| kipia.stock | 2040 | `d3dfbdeb3a5b1ab2` | `d3dfbdeb3a5b1ab2` | ✓ |
| kipia.stock_audit | 0 | `0000000000000000` | `0000000000000000` | ✓ |
| kipia.part_compatibility | 1047 | `62660aa749241902` | `62660aa749241902` | ✓ |
| kipia.supplier | 40 | `e9f66a47cf210eb4` | `e9f66a47cf210eb4` | ✓ |
| kipia.supplier_part | 2030 | `1a393ae6a5e6275d` | `1a393ae6a5e6275d` | ✓ |
| kipia.supplier_facility | 291 | `8bfabf57c1d4e8a3` | `8bfabf57c1d4e8a3` | ✓ |
| kipia.part_facility | 2934 | `4e57882df6528864` | `4e57882df6528864` | ✓ |
| kipia.purchase_order | 900 | `4557349e5d5beedc` | `4557349e5d5beedc` | ✓ |
| kipia.purchase_order_line | 3235 | `80f79059a315691a` | `80f79059a315691a` | ✓ |

## Потенциальные ключи (нормализация)

Ключи — детерминанты всех функциональных зависимостей. Совпадение множеств ключей каждой таблицы (по каталогам обеих СУБД) означает, что отношения находятся в тех же нормальных формах.

| таблица | ключи в источнике | ключи в цели | совпадает |
|---|---|---|:---:|
| org_unit_type | PK(unit_type_code); UQ(type_name) | PK(unit_type_code); UQ(type_name) | ✓ |
| facility_type | PK(facility_type_code); UQ(type_name) | PK(facility_type_code); UQ(type_name) | ✓ |
| manufacturer | PK(manufacturer_id); UQ(manufacturer_name) | PK(manufacturer_id); UQ(manufacturer_name) | ✓ |
| meas_unit | PK(meas_unit_code); UQ(unit_name) | PK(meas_unit_code); UQ(unit_name) | ✓ |
| equipment_type | PK(equipment_type_id); UQ(type_code); UQ(type_name) | PK(equipment_type_id); UQ(type_code); UQ(type_name) | ✓ |
| equip_status | PK(status_code); UQ(status_name) | PK(status_code); UQ(status_name) | ✓ |
| maint_type | PK(maint_type_code); UQ(type_name) | PK(maint_type_code); UQ(type_name) | ✓ |
| org_unit | PK(org_unit_id); UQ(parent_id, unit_name); UQ(unit_code) | PK(org_unit_id); UQ(parent_id, unit_name); UQ(unit_code) | ✓ |
| facility | PK(facility_id); UQ(facility_code); UQ(latitude, longitude) | PK(facility_id); UQ(facility_code); UQ(latitude, longitude) | ✓ |
| equipment_model | PK(model_id); UQ(manufacturer_id, model_name) | PK(model_id); UQ(manufacturer_id, model_name) | ✓ |
| sensor_model | PK(model_id) | PK(model_id) | ✓ |
| valve_model | PK(model_id) | PK(model_id) | ✓ |
| equipment | PK(equipment_id); UQ(model_id, serial_no) | PK(equipment_id); UQ(model_id, serial_no) | ✓ |
| sensor | PK(equipment_id); UQ(tag) | PK(equipment_id); UQ(tag) | ✓ |
| valve | PK(equipment_id); UQ(tag) | PK(equipment_id); UQ(tag) | ✓ |
| equip_status_hist | PK(equipment_id, valid_from) | PK(equipment_id, valid_from) | ✓ |
| measurement | PK(measured_at, sensor_id) | PK(measured_at, sensor_id) | ✓ |
| alarm_event | PK(raised_at, sensor_id) | PK(raised_at, sensor_id) | ✓ |
| maint_order | PK(order_id); UQ(order_no) | PK(order_id); UQ(order_no) | ✓ |
| maint_task | PK(line_no, order_id) | PK(line_no, order_id) | ✓ |
| error_log | PK(log_id) | PK(log_id) | ✓ |
| position | PK(position_id); UQ(position_name) | PK(position_id); UQ(position_name) | ✓ |
| qualification | PK(qualification_code); UQ(qualification_name) | PK(qualification_code); UQ(qualification_name) | ✓ |
| employee | PK(employee_id); UQ(email); UQ(personnel_no) | PK(employee_id); UQ(email); UQ(personnel_no) | ✓ |
| employee_phone | PK(employee_id, phone_no) | PK(employee_id, phone_no) | ✓ |
| employee_qualification | PK(employee_id, issued_on, qualification_code); UQ(certificate_no) | PK(employee_id, issued_on, qualification_code); UQ(certificate_no) | ✓ |
| employee_absence | PK(absence_id); UQ(employee_id, starts_at) | PK(absence_id); UQ(employee_id, starts_at) | ✓ |
| calibration | PK(calibration_id); UQ(calibrated_on, sensor_id); UQ(certificate_no) | PK(calibration_id); UQ(calibrated_on, sensor_id); UQ(certificate_no) | ✓ |
| maint_assignment | PK(employee_id, order_id); UQ(order_id) WHERE assignment_role = 'lead' | PK(employee_id, order_id); UQ(order_id) WHERE assignment_role = 'lead' | ✓ |
| warehouse | PK(warehouse_id); UQ(warehouse_code); UQ(warehouse_name) | PK(warehouse_id); UQ(warehouse_code); UQ(warehouse_name) | ✓ |
| part_category | PK(category_id); UQ(category_name); UQ(category_node) | PK(category_id); UQ(category_name); UQ(category_node) | ✓ |
| spare_part | PK(part_id); UQ(part_no) | PK(part_id); UQ(part_no) | ✓ |
| stock | PK(part_id, warehouse_id) | PK(part_id, warehouse_id) | ✓ |
| stock_audit | PK(audit_id) | PK(audit_id) | ✓ |
| part_compatibility | PK(equipment_type_id, part_id) | PK(equipment_type_id, part_id) | ✓ |
| supplier | PK(supplier_id); UQ(inn); UQ(supplier_name) | PK(supplier_id); UQ(inn); UQ(supplier_name) | ✓ |
| supplier_part | PK(part_id, supplier_id) | PK(part_id, supplier_id) | ✓ |
| supplier_facility | PK(facility_id, supplier_id) | PK(facility_id, supplier_id) | ✓ |
| part_facility | PK(facility_id, part_id) | PK(facility_id, part_id) | ✓ |
| purchase_order | PK(purchase_order_id); UQ(po_no) | PK(purchase_order_id); UQ(po_no) | ✓ |
| purchase_order_line | PK(line_number, purchase_order_id); UQ(part_id, purchase_order_id) | PK(line_number, purchase_order_id); UQ(part_id, purchase_order_id) | ✓ |

