# Сравнение трёх целевых баз

время: 2026-12-10 16:43

**Итог:** cross: OK

## Три миграции — одинаковый результат

| таблица | строк | kipia_oracle | kipia_mysql | kipia_mssql | совпадает |
|---|---:|---|---|---|:---:|
| org_unit_type | 4 | `23362a2adb28` | `23362a2adb28` | `23362a2adb28` | ✓ |
| facility_type | 4 | `2f6ac499a42b` | `2f6ac499a42b` | `2f6ac499a42b` | ✓ |
| manufacturer | 18 | `812418dd226b` | `812418dd226b` | `812418dd226b` | ✓ |
| meas_unit | 6 | `34cc65ec37d3` | `34cc65ec37d3` | `34cc65ec37d3` | ✓ |
| equipment_type | 11 | `4dd5128de691` | `4dd5128de691` | `4dd5128de691` | ✓ |
| equip_status | 4 | `1aae9725b566` | `1aae9725b566` | `1aae9725b566` | ✓ |
| maint_type | 5 | `1f56abeb5d27` | `1f56abeb5d27` | `1f56abeb5d27` | ✓ |
| org_unit | 41 | `1601e3aedc84` | `1601e3aedc84` | `1601e3aedc84` | ✓ |
| facility | 60 | `2031ca2d7010` | `2031ca2d7010` | `2031ca2d7010` | ✓ |
| equipment_model | 39 | `12cb44559abb` | `12cb44559abb` | `12cb44559abb` | ✓ |
| sensor_model | 24 | `beb0f6c8e594` | `beb0f6c8e594` | `beb0f6c8e594` | ✓ |
| valve_model | 10 | `54c9735e7385` | `54c9735e7385` | `54c9735e7385` | ✓ |
| equipment | 1208 | `25ccb96b4873` | `25ccb96b4873` | `25ccb96b4873` | ✓ |
| sensor | 560 | `10d8862ae876` | `10d8862ae876` | `10d8862ae876` | ✓ |
| valve | 520 | `fd6446a79708` | `fd6446a79708` | `fd6446a79708` | ✓ |
| equip_status_hist | 1828 | `38a57ca16830` | `38a57ca16830` | `38a57ca16830` | ✓ |
| measurement | 101920 | `c70b3ec66c62` | `c70b3ec66c62` | `c70b3ec66c62` | ✓ |
| alarm_event | 2832 | `576e89010236` | `576e89010236` | `576e89010236` | ✓ |
| maint_order | 2548 | `4ffda6c01482` | `4ffda6c01482` | `4ffda6c01482` | ✓ |
| maint_task | 10253 | `13e9ac8560b5` | `13e9ac8560b5` | `13e9ac8560b5` | ✓ |
| error_log | 0 | `0` | `0` | `0` | ✓ |
| position | 14 | `71d5b01f746b` | `71d5b01f746b` | `71d5b01f746b` | ✓ |
| qualification | 10 | `564e9db0db90` | `564e9db0db90` | `564e9db0db90` | ✓ |
| employee | 420 | `d08ab5852c35` | `d08ab5852c35` | `d08ab5852c35` | ✓ |
| employee_phone | 668 | `148be0680472` | `148be0680472` | `148be0680472` | ✓ |
| employee_qualification | 4409 | `88dbfcbf0a15` | `88dbfcbf0a15` | `88dbfcbf0a15` | ✓ |
| employee_absence | 1689 | `33865f96cf39` | `33865f96cf39` | `33865f96cf39` | ✓ |
| calibration | 2101 | `42c3975b6021` | `42c3975b6021` | `42c3975b6021` | ✓ |
| maint_assignment | 5348 | `a7fdee326071` | `a7fdee326071` | `a7fdee326071` | ✓ |
| warehouse | 9 | `411f6da2e515` | `411f6da2e515` | `411f6da2e515` | ✓ |
| part_category | 16 | `7fa4d308b95a` | `7fa4d308b95a` | `7fa4d308b95a` | ✓ |
| spare_part | 600 | `12660cd6f0d6` | `12660cd6f0d6` | `12660cd6f0d6` | ✓ |
| stock | 2040 | `3f078c062a6e` | `3f078c062a6e` | `3f078c062a6e` | ✓ |
| stock_audit | 0 | `0` | `0` | `0` | ✓ |
| part_compatibility | 1047 | `210ea5f85420` | `210ea5f85420` | `210ea5f85420` | ✓ |
| supplier | 40 | `13f0bba9e451` | `13f0bba9e451` | `13f0bba9e451` | ✓ |
| supplier_part | 2030 | `3e31e3d5a099` | `3e31e3d5a099` | `3e31e3d5a099` | ✓ |
| supplier_facility | 291 | `8d2d9acc194a` | `8d2d9acc194a` | `8d2d9acc194a` | ✓ |
| part_facility | 2934 | `5c0198fa2c7d` | `5c0198fa2c7d` | `5c0198fa2c7d` | ✓ |
| purchase_order | 900 | `1c01a152923a` | `1c01a152923a` | `1c01a152923a` | ✓ |
| purchase_order_line | 3235 | `64f84b6eba3d` | `64f84b6eba3d` | `64f84b6eba3d` | ✓ |

