#!/usr/bin/env python3
"""
Генератор синтетических данных — одинаковых для трёх исходных СУБД.

Модель (41 таблица, generator/spec.py) целиком живёт в каждой СУБД:
  Oracle — схема KIPIA, MySQL — база kipia, MS SQL — база Kipia.
Данные одни и те же, отличаются только форматы файлов загрузки,
«родные» для каждой СУБД:

  data/oracle/csv/<table>.csv + ctl/*.ctl + load.sh   SQL*Loader (UTF-8, CSV, пусто = NULL)
  data/mysql/<table>.tsv + load.sql                   LOAD DATA INFILE (UTF-8, TAB, \\N = NULL)
  data/mssql/<table>.tsv + load.sql                   BULK INSERT (UTF-16LE с BOM, TAB, пусто = NULL)

Самая большая таблица — measurement (телеметрия датчиков): шаг --meas-minutes
(по умолчанию 24 мин -> около 10 млн строк). Она не хранится в памяти,
а пишется потоком сразу в три файла; тревоги вычисляются тем же алгоритмом,
что и триггер trg_measurement_alarm.

Запуск:  python3 generate.py [--meas-minutes 24] [--seed 2026] [--out ../data]
Зависимости: только стандартная библиотека Python 3.10+.
"""
from __future__ import annotations

import argparse
import csv
import io
import json
import math
import random
import time
import sys
import uuid
from collections import defaultdict
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

from spec import TABLES, BY_NAME, DATA_TABLES, T

MSK = timezone(timedelta(hours=3))
MEAS_FROM = datetime(2026, 1, 1)           # UTC
MEAS_TO = datetime(2026, 11, 1)            # UTC, не включительно
TODAY = date(2026, 11, 1)

# --------------------------------------------------------------------------
# Справочные наборы
# --------------------------------------------------------------------------
MALE_FIRST = ["Александр", "Алексей", "Андрей", "Антон", "Артём", "Борис", "Вадим", "Валерий", "Василий",
              "Виктор", "Виталий", "Владимир", "Вячеслав", "Геннадий", "Денис", "Дмитрий", "Евгений", "Егор",
              "Иван", "Игорь", "Илья", "Кирилл", "Константин", "Леонид", "Максим", "Михаил", "Никита",
              "Николай", "Олег", "Павел", "Пётр", "Роман", "Руслан", "Сергей", "Станислав", "Степан",
              "Тимур", "Фёдор", "Юрий", "Ярослав"]
FEMALE_FIRST = ["Алина", "Анастасия", "Анна", "Валентина", "Вера", "Галина", "Дарья", "Евгения", "Екатерина",
                "Елена", "Ирина", "Ксения", "Лариса", "Любовь", "Людмила", "Марина", "Мария", "Наталья",
                "Нина", "Оксана", "Ольга", "Полина", "Светлана", "Татьяна", "Юлия"]
PATRONYMIC_BASE = ["Александров", "Алексеев", "Андреев", "Борисов", "Васильев", "Викторов", "Владимиров",
                   "Геннадьев", "Дмитриев", "Евгеньев", "Иванов", "Игорев", "Константинов", "Михайлов",
                   "Николаев", "Олегов", "Павлов", "Петров", "Романов", "Сергеев", "Юрьев", "Фёдоров"]
SURNAME_BASE = ["Иванов", "Петров", "Сидоров", "Смирнов", "Кузнецов", "Попов", "Соколов", "Лебедев",
                "Козлов", "Новиков", "Морозов", "Волков", "Алексеев", "Лебедев", "Семёнов", "Егоров",
                "Павлов", "Козлов", "Степанов", "Николаев", "Орлов", "Андреев", "Макаров", "Никитин",
                "Захаров", "Зайцев", "Соловьёв", "Борисов", "Яковлев", "Григорьев", "Романов", "Воробьёв",
                "Сергеев", "Фролов", "Александров", "Дмитриев", "Королёв", "Гусев", "Киселёв", "Ильин",
                "Максимов", "Поляков", "Сорокин", "Виноградов", "Ковалёв", "Белов", "Медведев", "Антонов",
                "Тарасов", "Жуков", "Баранов", "Филиппов", "Комаров", "Давыдов", "Беляев", "Герасимов",
                "Богданов", "Осипов", "Сидоров", "Матвеев", "Титов", "Марков", "Миронов", "Крылов",
                "Куликов", "Карпов", "Власов", "Мельников", "Денисов", "Гаврилов", "Тихонов", "Казаков"]
SURNAME_BASE = sorted(set(SURNAME_BASE))

TRANSLIT = dict(zip("абвгдеёжзийклмнопрстуфхцчшщъыьэюя",
                    ["a", "b", "v", "g", "d", "e", "e", "zh", "z", "i", "y", "k", "l", "m", "n", "o", "p",
                     "r", "s", "t", "u", "f", "kh", "ts", "ch", "sh", "shch", "", "y", "", "e", "yu", "ya"]))


def translit(s: str) -> str:
    return "".join(TRANSLIT.get(ch, ch) for ch in s.lower())


# --------------------------------------------------------------------------
# Вспомогательные функции
# --------------------------------------------------------------------------
def inn10(rnd: random.Random) -> str:
    """ИНН юридического лица с корректной контрольной цифрой."""
    while True:
        d = [rnd.randint(0, 9) for _ in range(9)]
        d[0] = rnd.randint(1, 9)
        c = sum(a * b for a, b in zip(d, [2, 4, 10, 3, 5, 9, 4, 6, 8])) % 11 % 10
        return "".join(map(str, d)) + str(c)


class Rows(dict):
    """table -> list[dict]; плюс проверка уникальных ключей."""

    def add(self, table: str, **row):
        self.setdefault(table, []).append(row)
        return row


def check_unique(rows: list[dict], cols: tuple[str, ...], table: str, nulls_distinct=False):
    seen = set()
    for r in rows:
        key = tuple(r.get(c) for c in cols)
        if nulls_distinct and any(v is None for v in key):
            continue
        if key in seen:
            raise AssertionError(f"{table}: дубликат ключа {cols} = {key}")
        seen.add(key)


# --------------------------------------------------------------------------
# Система A
# --------------------------------------------------------------------------
UNITS = [("MPA", "МПа", "давление"), ("KPA", "кПа", "перепад давления"), ("DEGC", "°C", "температура"),
         ("M3H", "м³/ч", "объёмный расход"), ("PCT_LEL", "% НКПР", "довзрывоопасная концентрация"),
         ("MM", "мм", "уровень")]

MANUFACTURERS = [  # (name, country)
    ("Промышленная группа «Метран»", "RU"), ("НПП «ЭЛЕМЕР»", "RU"), ("ОАО «Теплоприбор»", "RU"),
    ("ООО «Манотомь»", "RU"), ("АО «Сибнефтеавтоматика»", "RU"), ("НПФ «Вымпел»", "RU"),
    ("ООО «ИРВИС»", "RU"), ("ФГУП «СПО «Аналитприбор»", "RU"), ("АО «Тяжпромарматура»", "RU"),
    ("Благовещенский арматурный завод", "RU"), ("ООО «Прософт-Системы»", "RU"), ("ООО «Производственная компания ОВЕН»", "RU"),
    ("ООО «Лимако»", "RU"), ("Emerson Electric", "US"), ("Yokogawa Electric", "JP"),
    ("Siemens AG", "DE"), ("Cameron (SLB)", "US"), ("Drägerwerk AG", "DE"),
]

# (type_code, name, class, tag prefix)
EQ_TYPES = [
    ("PT", "Датчик избыточного давления", "S", "PT"),
    ("PDT", "Датчик перепада давления", "S", "PDT"),
    ("TT", "Датчик температуры", "S", "TT"),
    ("FT", "Расходомер газа", "S", "FT"),
    ("GD", "Сигнализатор загазованности", "S", "GD"),
    ("LT", "Уровнемер", "S", "LT"),
    ("BV", "Кран шаровой", "V", "BV"),
    ("GV", "Задвижка клиновая", "V", "GV"),
    ("PCV", "Регулятор давления газа", "V", "PCV"),
    ("FC", "Вычислитель расхода газа", "O", None),
    ("PLC", "Программируемый логический контроллер", "O", None),
]

# sensor models: type, manufacturer index, name, unit, min, max, accuracy, interval months
SENSOR_MODELS = [
    ("PT", 0, "Метран-150TG", "MPA", 0, 10, 0.075, 60), ("PT", 0, "Метран-75G", "MPA", 0, 10, 0.25, 48),
    ("PT", 1, "АИР-20/М2-ДИ", "MPA", 0, 16, 0.1, 60), ("PT", 1, "ЭЛЕМЕР-100-ДИ", "MPA", 0, 10, 0.15, 60),
    ("PT", 3, "МП4-Уф", "MPA", 0, 10, 1.5, 12), ("PT", 13, "Rosemount 3051TG", "MPA", 0, 10, 0.065, 60),
    ("PT", 14, "EJA530E", "MPA", 0, 16, 0.055, 60), ("PT", 15, "SITRANS P DS III", "MPA", 0, 16, 0.065, 60),
    ("PDT", 0, "Метран-150CD", "KPA", 0, 250, 0.075, 60), ("PDT", 1, "АИР-20/М2-ДД", "KPA", 0, 250, 0.1, 60),
    ("PDT", 13, "Rosemount 3051CD", "KPA", 0, 250, 0.065, 60), ("PDT", 14, "EJA110E", "KPA", 0, 100, 0.055, 60),
    ("TT", 0, "Метран-286", "DEGC", -50, 150, 0.25, 48), ("TT", 2, "ТСПУ-0104", "DEGC", -50, 150, 0.5, 24),
    ("TT", 1, "ТСМУ-205", "DEGC", -50, 150, 0.5, 24), ("TT", 13, "Rosemount 644", "DEGC", -50, 150, 0.15, 60),
    ("FT", 5, "ГиперФлоу-3Пм", "M3H", 0, 50000, 0.5, 48), ("FT", 6, "ИРВИС-РС4М-Ультра", "M3H", 0, 30000, 1.0, 48),
    ("FT", 4, "СВГ.М-1600", "M3H", 0, 20000, 1.5, 36), ("FT", 13, "Rosemount 8800D", "M3H", 0, 40000, 0.65, 60),
    ("GD", 7, "СТМ-30-50", "PCT_LEL", 0, 100, 5.0, 12), ("GD", 17, "Polytron 8200", "PCT_LEL", 0, 100, 3.0, 12),
    ("LT", 12, "УЛМ-11", "MM", 0, 3000, 0.2, 36), ("LT", 13, "Rosemount 5300", "MM", 0, 3000, 0.1, 60),
]
# valve models: type, manufacturer, name, dn, pn, drive
VALVE_MODELS = [
    ("BV", 8, "КШ 11лс(6)768п DN300", 300, 8.0, "PNEUMATIC"), ("BV", 8, "КШ 11лс(6)768п DN700", 700, 8.0, "PNEUMATIC"),
    ("BV", 8, "КШ 11лс(6)768п DN1000", 1000, 8.0, "HYDRAULIC"), ("BV", 9, "КШ 11с67п DN150", 150, 8.0, "MANUAL"),
    ("BV", 9, "КШ 11с67п DN50", 50, 16.0, "MANUAL"), ("BV", 16, "Cameron T31 DN700", 700, 10.0, "PNEUMATIC"),
    ("GV", 9, "ЗКС 30с15нж DN200", 200, 4.0, "ELECTRIC"), ("GV", 9, "ЗКС 30с15нж DN100", 100, 4.0, "MANUAL"),
    ("PCV", 4, "РДГ-150В", 150, 1.2, "PNEUMATIC"), ("PCV", 13, "Fisher EZR DN100", 100, 10.0, "PNEUMATIC"),
]
OTHER_MODELS = [
    ("FC", 4, "СуперФлоу-IIЕ"), ("FC", 13, "FloBoss S600+"), ("PLC", 10, "REGUL R500"),
    ("PLC", 15, "SIMATIC S7-1500"), ("PLC", 11, "ОВЕН ПЛК210"),
]

FACILITY_TYPES = [("KS", "Компрессорная станция"), ("KU", "Крановый узел линейной части"),
                  ("GRS", "Газораспределительная станция"), ("GIS", "Газоизмерительная станция")]
# (sensors, valves, other) per facility type
FACILITY_MIX = {"KS": (30, 20, 6), "KU": (4, 8, 1), "GRS": (8, 6, 2), "GIS": (12, 4, 3)}
# sensor type weights per facility type
SENSOR_WEIGHTS = {"KS": {"PT": 8, "PDT": 4, "TT": 6, "FT": 2, "GD": 6, "LT": 2},
                  "KU": {"PT": 3, "TT": 1, "GD": 1},
                  "GRS": {"PT": 4, "TT": 2, "FT": 2, "GD": 2},
                  "GIS": {"PT": 3, "PDT": 3, "TT": 3, "FT": 3}}
VALVE_WEIGHTS = {"KS": {"BV": 6, "GV": 2, "PCV": 1}, "KU": {"BV": 1}, "GRS": {"BV": 2, "GV": 1, "PCV": 2},
                 "GIS": {"BV": 2, "GV": 1}}

STATUSES = [("IN_SERVICE", "В эксплуатации"), ("RESERVE", "В резерве"), ("REPAIR", "В ремонте"),
            ("DECOMMISSIONED", "Выведено из эксплуатации")]
MAINT_TYPES = [("TO1", "Техническое обслуживание ТО-1"), ("TO2", "Техническое обслуживание ТО-2"),
               ("TR", "Текущий ремонт"), ("KR", "Капитальный ремонт"),
               ("AVR", "Аварийно-восстановительные работы")]
MAINT_HOURS = {"TO1": 4, "TO2": 8, "TR": 16, "KR": 72, "AVR": 12}
TASKS = {
    "S": ["Внешний осмотр, проверка маркировки и пломб", "Проверка герметичности импульсных линий",
          "Продувка импульсных линий", "Проверка нуля и диапазона", "Проверка сигнала 4–20 мА в АСУ ТП",
          "Проверка срабатывания уставок", "Чистка и подтяжка клеммных соединений",
          "Замена уплотнительных колец", "Корректировка нуля по месту"],
    "V": ["Внешний осмотр, проверка герметичности затвора", "Набивка смазки в узел шпинделя",
          "Перестановка затвора с проверкой времени хода", "Проверка концевых выключателей",
          "Проверка блока управления пневмоприводом", "Подтяжка фланцевых соединений",
          "Замена уплотнений штока", "Проверка индикатора положения"],
    "O": ["Проверка напряжения питания и заземления", "Резервное копирование конфигурации",
          "Проверка журналов событий", "Обновление встроенного ПО по бюллетеню", "Чистка фильтров шкафа",
          "Проверка обмена по Modbus с АСУ ТП"],
}

ORG_TYPES = [("ENT", "Предприятие"), ("BRN", "Филиал (ЛПУМГ)"), ("SRV", "Служба"), ("SEC", "Участок")]
BRANCHES = [("N", "Северное ЛПУМГ", 56.6, 37.4), ("S", "Южное ЛПУМГ", 54.4, 37.6),
            ("E", "Восточное ЛПУМГ", 55.8, 39.6), ("W", "Западное ЛПУМГ", 55.6, 35.4)]
SERVICES = [("GKS", "Газокомпрессорная служба", ["KS"]), ("LES", "Линейно-эксплуатационная служба", ["KU", "GIS"]),
            ("GRS", "Служба ГРС", ["GRS"])]
PER_BRANCH = {"KS": 2, "KU": 7, "GRS": 5, "GIS": 1}


def gen_system_a(rnd: random.Random, rows: Rows, scale: float, employees_by_branch: dict, metrologists: list):
    for code, name in ORG_TYPES:
        rows.add("org_unit_type", unit_type_code=code, type_name=name)
    for code, name in FACILITY_TYPES:
        rows.add("facility_type", facility_type_code=code, type_name=name)
    for i, (name, cc) in enumerate(MANUFACTURERS, 1):
        rows.add("manufacturer", manufacturer_id=i, manufacturer_name=name, country_code=cc)
    for code, name, q in UNITS:
        rows.add("meas_unit", meas_unit_code=code, unit_name=name, quantity_name=q)
    type_id = {}
    for i, (code, name, cls, _) in enumerate(EQ_TYPES, 1):
        rows.add("equipment_type", equipment_type_id=i, type_code=code, type_name=name, equipment_class=cls)
        type_id[code] = i
    for code, name in STATUSES:
        rows.add("equip_status", status_code=code, status_name=name)
    for code, name in MAINT_TYPES:
        rows.add("maint_type", maint_type_code=code, type_name=name)

    # --- оргструктура (рекурсия), родители раньше потомков
    oid = 0

    def org(parent, typ, code, name):
        nonlocal oid
        oid += 1
        rows.add("org_unit", org_unit_id=oid, parent_id=parent, unit_type_code=typ, unit_code=code, unit_name=name)
        return oid

    root = org(None, "ENT", "GTP", "ООО «Газотранспортное предприятие «Центр»» (учебное)")
    sections_by_kind = defaultdict(list)       # facility type -> [(section_id, branch_code)]
    branch_of_unit = {root: None}
    units_of_branch = defaultdict(list)
    for bcode, bname, _, _ in BRANCHES:
        b = org(root, "BRN", f"LPU-{bcode}", bname)
        branch_of_unit[b] = bcode
        units_of_branch[bcode].append(b)
        for scode, sname, kinds in SERVICES:
            s = org(b, "SRV", f"LPU-{bcode}-{scode}", sname)
            branch_of_unit[s] = bcode
            units_of_branch[bcode].append(s)
            for k in (1, 2):
                sec = org(s, "SEC", f"LPU-{bcode}-{scode}-{k}", f"Участок № {k}")
                branch_of_unit[sec] = bcode
                units_of_branch[bcode].append(sec)
                for kind in kinds:
                    sections_by_kind[(bcode, kind)].append(sec)

    # --- объекты
    fid = 0
    facility_branch = {}
    facility_kind = {}
    coords = set()
    for bcode, bname, lat0, lon0 in BRANCHES:
        for kind, n in PER_BRANCH.items():
            for k in range(1, n + 1):
                fid += 1
                sec = rnd.choice(sections_by_kind[(bcode, kind)])
                while True:
                    lat = round(lat0 + rnd.uniform(-0.9, 0.9), 6)
                    lon = round(lon0 + rnd.uniform(-1.4, 1.4), 6)
                    if (lat, lon) not in coords:
                        coords.add((lat, lon))
                        break
                label = {"KS": "КС", "KU": "КУ", "GRS": "ГРС", "GIS": "ГИС"}[kind]
                rows.add("facility", facility_id=fid, org_unit_id=sec, facility_type_code=kind,
                         facility_code=f"{kind}-{bcode}{k:02d}",
                         facility_name=f"{label} «{bname.split()[0]}-{k}»",
                         latitude=lat, longitude=lon,
                         commissioned_on=date(rnd.randint(1975, 2015), rnd.randint(1, 12), rnd.randint(1, 28)))
                facility_branch[fid] = bcode
                facility_kind[fid] = kind

    # --- модели
    mid = 0
    sensor_models_by_type = defaultdict(list)
    valve_models_by_type = defaultdict(list)
    other_models = []
    model_info = {}
    specs_ip = ["IP65", "IP66", "IP67", "IP68"]
    specs_ex = ["1Ex d IIC T6 Gb", "0Ex ia IIC T4 Ga", "1Ex db IIB T4 Gb", None]
    for (t, m, name, unit, lo, hi, acc, interval) in SENSOR_MODELS:
        mid += 1
        spec = {"ip": rnd.choice(specs_ip), "output": rnd.choice(["4-20 mA/HART", "4-20 mA", "Modbus RTU"]),
                "weightKg": round(rnd.uniform(0.4, 4.5), 1)}
        ex = rnd.choice(specs_ex)
        if ex:
            spec["exProtection"] = ex
        rows.add("equipment_model", model_id=mid, manufacturer_id=m + 1, equipment_type_id=type_id[t],
                 model_name=name, spec_json=json.dumps(spec, ensure_ascii=False))
        rows.add("sensor_model", model_id=mid, meas_unit_code=unit, range_min=float(lo), range_max=float(hi),
                 accuracy_class=acc, calib_interval_months=interval)
        sensor_models_by_type[t].append(mid)
        model_info[mid] = dict(cls="S", type=t, lo=lo, hi=hi, acc=acc, interval=interval, name=name)
    for (t, m, name, dn, pn, drive) in VALVE_MODELS:
        mid += 1
        spec = {"bodyMaterial": rnd.choice(["09Г2С", "20ГЛ", "ASTM A216 WCB"]), "climate": "УХЛ1",
                "connection": rnd.choice(["под приварку", "фланцевое"])}
        rows.add("equipment_model", model_id=mid, manufacturer_id=m + 1, equipment_type_id=type_id[t],
                 model_name=name, spec_json=json.dumps(spec, ensure_ascii=False))
        rows.add("valve_model", model_id=mid, dn=dn, pn=pn, drive_type=drive)
        valve_models_by_type[t].append(mid)
        model_info[mid] = dict(cls="V", type=t, name=name)
    for (t, m, name) in OTHER_MODELS:
        mid += 1
        rows.add("equipment_model", model_id=mid, manufacturer_id=m + 1, equipment_type_id=type_id[t],
                 model_name=name, spec_json=json.dumps({"powerV": 24, "mtbfH": rnd.choice([100000, 150000])}))
        other_models.append(mid)
        model_info[mid] = dict(cls="O", type=t, name=name)

    # --- экземпляры оборудования
    eid = 0
    serials = set()
    tags = set()
    sensors = []          # (equipment_id, model_id, installed_on, low, high, facility)
    equipment_facility = {}
    equipment_class = {}
    equipment_installed = {}

    def pick(weights: dict) -> str:
        keys = list(weights)
        return rnd.choices(keys, weights=[weights[k] for k in keys])[0]

    def new_serial(model_id):
        while True:
            s = f"{rnd.randint(10, 99)}{rnd.randint(100000, 999999)}"
            if (model_id, s) not in serials:
                serials.add((model_id, s))
                return s

    def new_tag(prefix, fac):
        k = 1
        while f"{prefix}-{fac:03d}{k:02d}" in tags:
            k += 1
        t = f"{prefix}-{fac:03d}{k:02d}"
        tags.add(t)
        return t

    for fac in range(1, fid + 1):
        kind = facility_kind[fac]
        ns, nv, no = FACILITY_MIX[kind]
        ns, nv, no = (max(1, round(x * scale)) for x in (ns, nv, no))
        plan = [("S", None)] * ns + [("V", None)] * nv + [("O", None)] * no
        for cls, _ in plan:
            eid += 1
            if cls == "S":
                t = pick(SENSOR_WEIGHTS[kind])
                model = rnd.choice(sensor_models_by_type[t])
            elif cls == "V":
                t = pick(VALVE_WEIGHTS[kind])
                model = rnd.choice(valve_models_by_type[t])
            else:
                model = rnd.choice(other_models)
                t = model_info[model]["type"]
            installed = date(rnd.randint(2008, 2025), rnd.randint(1, 12), rnd.randint(1, 28))
            manufactured = installed - timedelta(days=rnd.randint(30, 400))
            passport = None
            if rnd.random() < 0.85:
                passport = (f'<passport model="{model_info[model]["name"]}">'
                            f"<manufactured>{manufactured.isoformat()}</manufactured>"
                            f"<warrantyMonths>{rnd.choice([12, 24, 36, 60])}</warrantyMonths>"
                            f"<otk>ОТК-{rnd.randint(1, 40)}</otk></passport>")
            rows.add("equipment", equipment_id=eid, model_id=model, serial_no=new_serial(model),
                     facility_id=fac, installed_on=installed, passport=passport)
            equipment_facility[eid] = fac
            equipment_class[eid] = cls
            equipment_installed[eid] = installed
            if cls == "S":
                mi = model_info[model]
                span = mi["hi"] - mi["lo"]
                nominal = mi["lo"] + span * rnd.uniform(0.35, 0.65)
                low = high = None
                if rnd.random() < 0.75:
                    low = round(nominal - span * 0.12, 3)
                    high = round(nominal + span * 0.12, 3)
                prefix = next(p for c, _, _, p in EQ_TYPES if c == t)
                rows.add("sensor", equipment_id=eid, tag=new_tag(prefix, fac), setpoint_low=low, setpoint_high=high)
                sensors.append((eid, model, installed, low, high, nominal, span))
            elif cls == "V":
                prefix = next(p for c, _, _, p in EQ_TYPES if c == t)
                rows.add("valve", equipment_id=eid, tag=new_tag(prefix, fac),
                         normal_position=rnd.choices(["O", "C"], weights=[4, 1])[0])

    # --- история статусов (6НФ)
    for e in range(1, eid + 1):
        t = datetime.combine(equipment_installed[e], datetime.min.time())
        rows.add("equip_status_hist", equipment_id=e, valid_from=t, status_code="IN_SERVICE")
        r = rnd.random()
        if r < 0.25:
            t1 = t + timedelta(days=rnd.randint(200, 3000), hours=rnd.randint(8, 16))
            if t1 < datetime(2026, 9, 1):
                rows.add("equip_status_hist", equipment_id=e, valid_from=t1, status_code="REPAIR")
                t2 = t1 + timedelta(days=rnd.randint(2, 40))
                rows.add("equip_status_hist", equipment_id=e, valid_from=t2, status_code="IN_SERVICE")
        elif r < 0.30:
            t1 = t + timedelta(days=rnd.randint(100, 2000), hours=9)
            if t1 < datetime(2026, 9, 1):
                rows.add("equip_status_hist", equipment_id=e, valid_from=t1, status_code="RESERVE")
        elif r < 0.33 and equipment_class[e] != "S":
            t1 = datetime(2026, rnd.randint(1, 9), rnd.randint(1, 28), 10)
            if t1 > t:
                rows.add("equip_status_hist", equipment_id=e, valid_from=t1, status_code="DECOMMISSIONED")

    # --- измерения и тревоги генерируются потоком при записи файлов
    #     (см. stream_measurements) — 10 млн строк в памяти не держим

    # --- поверки (дата следующей НЕ хранится)
    cid = 0
    certs = set()
    for (sid, model, installed, *_rest) in sensors:
        mi = model_info[model]
        d = installed + timedelta(days=rnd.randint(-10, 0))
        used_days = set()
        while True:
            d = d + timedelta(days=round(mi["interval"] * 30.4) + rnd.randint(-25, 3))
            if d > date(2026, 9, 30):
                break
            attempts = [("F", None)] if rnd.random() < 0.04 else []
            attempts.append(("P", None))
            dd = d
            for res, _ in attempts:
                while dd in used_days:
                    dd += timedelta(days=1)
                used_days.add(dd)
                cid += 1
                while True:
                    cert = f"С-{dd.year}-{rnd.randint(100000, 999999)}"
                    if cert not in certs:
                        certs.add(cert)
                        break
                err = round(mi["acc"] * (rnd.uniform(0.1, 0.9) if res == "P" else rnd.uniform(1.1, 2.5)), 3)
                scan = None
                if rnd.random() < 0.03:
                    payload = f"%PDF-1.4 свидетельство {cert}".encode("utf-8") + bytes(rnd.getrandbits(8) for _ in range(64))
                    scan = "\\x" + payload.hex()
                rows.add("calibration", calibration_id=cid, sensor_id=sid, calibrated_on=dd, result=res,
                         max_error_pct=err, certificate_no=cert, certificate_scan=scan,
                         performed_by=rnd.choice(metrologists))
                dd = dd + timedelta(days=rnd.randint(7, 20))
            d = dd

    # --- наряды на ТО и строки
    order_id = 0
    orders = []
    start_window = date(2023, 1, 1)
    end_window = date(2026, 12, 31)
    days_window = (end_window - start_window).days
    for e in range(1, eid + 1):
        n = rnd.choices([0, 1, 2, 3, 4, 5], weights=[2, 4, 5, 4, 2, 1])[0]
        for _ in range(n):
            mt = rnd.choices(["TO1", "TO2", "TR", "KR", "AVR"], weights=[40, 25, 20, 3, 12])[0]
            order_id += 1
            ps = datetime.combine(start_window + timedelta(days=rnd.randint(0, days_window)),
                                  datetime.min.time()) + timedelta(hours=8)
            hours = MAINT_HOURS[mt] if mt != "AVR" else rnd.choice([6, 8, 12, 24])
            if ps.date() > TODAY:
                status = "PLANNED"
            elif (TODAY - ps.date()).days <= 6 and rnd.random() < 0.5:
                status = "IN_WORK"
            else:
                status = rnd.choices(["DONE", "CANCELLED"], weights=[94, 6])[0]
            a_start = a_end = None
            if status in ("IN_WORK", "DONE"):
                a_start = (ps + timedelta(minutes=rnd.randint(-30, 240))).replace(tzinfo=MSK)
                if status == "DONE":
                    a_end = a_start + timedelta(minutes=round(hours * 60 * rnd.uniform(0.7, 1.6)))
            desc = None
            if rnd.random() < 0.6:
                desc = {"TO1": "Плановое ТО-1 по графику.", "TO2": "Плановое ТО-2 по годовому графику ППР.",
                        "TR": "Текущий ремонт по результатам осмотра.",
                        "KR": "Капитальный ремонт с заменой узлов, допуск на газоопасные работы обязателен.",
                        "AVR": "Устранение отказа, зафиксированного диспетчером."}[mt]
            order_no = f"{mt}-{ps.year}-{order_id:06d}"
            rows.add("maint_order", order_id=order_id, order_no=order_no, equipment_id=e, maint_type_code=mt,
                     planned_start=ps, planned_duration=f"PT{hours}H", actual_start=a_start, actual_end=a_end,
                     order_status=status, description=desc)
            orders.append((order_id, e, status, ps))
            pool = TASKS[equipment_class[e]]
            for ln, text in enumerate(rnd.sample(pool, rnd.randint(2, min(6, len(pool)))), 1):
                done = 1 if status == "DONE" else (rnd.choice([0, 1]) if status == "IN_WORK" else 0)
                rows.add("maint_task", order_id=order_id, line_no=ln, task_text=text, done_flag=done)

    return dict(sensors=sensors, facility_branch=facility_branch, facility_kind=facility_kind, orders=orders,
                equipment_facility=equipment_facility, type_id=type_id, units_of_branch=units_of_branch,
                n_facilities=fid, root=root)


# --------------------------------------------------------------------------
# Система B
# --------------------------------------------------------------------------
POSITIONS = [("Начальник службы КИПиА", 14, "B"), ("Мастер участка КИПиА", 11, "B"),
             ("Инженер КИПиА 1 категории", 11, "W"), ("Инженер КИПиА 2 категории", 10, "W"),
             ("Инженер-метролог", 11, "M"), ("Поверитель средств измерений", 9, "M"),
             ("Слесарь КИПиА 6 разряда", 8, "W"), ("Слесарь КИПиА 5 разряда", 7, "W"),
             ("Слесарь КИПиА 4 разряда", 6, "W"), ("Электромонтёр по ремонту электрооборудования", 7, "W"),
             ("Инженер по автоматизации АСУ ТП", 11, "W"), ("Кладовщик", 4, "S"),
             ("Специалист по материально-техническому снабжению", 9, "S"), ("Техник", 6, "W")]
QUALIFICATIONS = [("EB3", "Электробезопасность, III группа до 1000 В", 1),
                  ("EB4", "Электробезопасность, IV группа до и выше 1000 В", 1),
                  ("EB5", "Электробезопасность, V группа", 1),
                  ("PB-B1", "Промышленная безопасность, область Б.1", 5),
                  ("PB-B7", "Промышленная безопасность, газоснабжение (Б.7)", 5),
                  ("GOR", "Газоопасные работы", 1), ("OGN", "Огневые работы", 1),
                  ("VYS", "Работы на высоте, 2 группа", 3), ("OT", "Охрана труда", 3),
                  ("METR", "Поверка средств измерений давления и температуры", 5)]
CATEGORIES = [("/1/", "Средства измерений и запчасти к ним"), ("/1/1/", "Сенсорные модули"),
              ("/1/2/", "Электронные блоки и платы"), ("/1/3/", "Импульсные линии и фитинги"),
              ("/2/", "Трубопроводная арматура"), ("/2/1/", "Уплотнения и прокладки"),
              ("/2/2/", "Приводы и редукторы"), ("/2/3/", "Сёдла, шары, затворы"),
              ("/3/", "Электротехника"), ("/3/1/", "Кабельная продукция"),
              ("/3/2/", "Клеммы и разъёмы"), ("/3/3/", "Блоки питания"),
              ("/4/", "Расходные материалы"), ("/4/1/", "Смазки и герметики"),
              ("/4/2/", "Крепёж"), ("/4/3/", "Фильтрующие элементы")]
PART_TEMPLATES = {
    "/1/1/": (["Сенсорный модуль {r}", "Мембранный блок {r}", "Чувствительный элемент {r}"], ["PT", "PDT", "TT"]),
    "/1/2/": (["Плата электроники {r}", "Модуль HART {r}", "Индикатор ЖКИ {r}"], ["PT", "PDT", "TT", "FT", "LT"]),
    "/1/3/": (["Вентильный блок {r}", "Ниппель соединительный {r}", "Трубка импульсная {r}"], ["PT", "PDT"]),
    "/2/1/": (["Кольцо уплотнительное {r}", "Прокладка спирально-навитая {r}", "Манжета штока {r}"], ["BV", "GV", "PCV"]),
    "/2/2/": (["Редуктор ручного дублёра {r}", "Пневмоцилиндр привода {r}", "Блок управления приводом {r}"], ["BV", "GV"]),
    "/2/3/": (["Седло затвора {r}", "Шар запорный {r}", "Клин задвижки {r}"], ["BV", "GV"]),
    "/3/1/": (["Кабель контрольный {r}", "Кабель экранированный {r}"], ["PT", "TT", "FC", "PLC"]),
    "/3/2/": (["Клеммник {r}", "Разъём {r}", "Кабельный ввод {r}"], ["PT", "TT", "GD", "FC", "PLC"]),
    "/3/3/": (["Блок питания {r}", "Барьер искрозащиты {r}"], ["PLC", "FC", "GD"]),
    "/4/1/": (["Смазка арматурная {r}", "Герметик резьбовой {r}"], ["BV", "GV"]),
    "/4/2/": (["Шпилька {r}", "Гайка {r}", "Болт {r}"], ["BV", "GV", "PCV"]),
    "/4/3/": (["Фильтроэлемент {r}", "Сетка фильтра {r}"], ["PCV", "FT"]),
}
SUPPLIER_WORDS_A = ["Пром", "Газ", "Техно", "Энерго", "Нефте", "Сиб", "Волга", "Урал", "Север", "Центр", "Мега", "Спец"]
SUPPLIER_WORDS_B = ["автоматика", "комплект", "снаб", "приборсервис", "арматура", "систем", "ресурс", "торг",
                    "монтаж", "контроль"]


def gen_system_b(rnd: random.Random, rows: Rows, scale: float, a: dict, n_employees: int):
    for i, (name, grade, _) in enumerate(POSITIONS, 1):
        rows.add("position", position_id=i, position_name=name, grade=grade)
    for code, name, _ in QUALIFICATIONS:
        rows.add("qualification", qualification_code=code, qualification_name=name)
    validity = {c: y for c, _, y in QUALIFICATIONS}

    # --- сотрудники
    emails_ci = set()
    pnos = set()
    staff_by_branch = defaultdict(list)
    metrologists = []
    employees = []
    for k in range(n_employees):
        male = rnd.random() < 0.82
        sur = rnd.choice(SURNAME_BASE)
        first = rnd.choice(MALE_FIRST if male else FEMALE_FIRST)
        pat_base = rnd.choice(PATRONYMIC_BASE)
        if male:
            last, middle = sur, pat_base + "ич"
        else:
            last = sur + "а"
            middle = pat_base + "на"
        if rnd.random() < 0.03:
            middle = None                       # нет отчества — NULL
        birth = date(rnd.randint(1962, 2003), rnd.randint(1, 12), rnd.randint(1, 28))
        hire_from = max(date(birth.year + 19, birth.month, birth.day), date(1990, 1, 1))
        hire = hire_from + timedelta(days=rnd.randint(0, max(1, (date(2026, 9, 30) - hire_from).days)))
        pos_i = rnd.choices(range(len(POSITIONS)), weights=[2, 5, 6, 8, 3, 3, 10, 12, 10, 6, 4, 4, 3, 5])[0]
        bcode = rnd.choice(list(a["units_of_branch"]))
        unit = rnd.choice(a["units_of_branch"][bcode])
        if POSITIONS[pos_i][2] == "M" and rnd.random() < 0.5:
            unit = a["root"]                    # метрологи частично в аппарате предприятия
        while True:
            pno = f"{rnd.randint(10000000, 99999999)}"
            if pno not in pnos:
                pnos.add(pno)
                break
        email = None
        if rnd.random() < 0.85:
            base = f"{translit(last)}.{translit(first)[0]}"
            cand, n = base, 1
            while f"{cand}@gtp-center.ru" in emails_ci:
                n += 1
                cand = f"{base}{n}"
            email = f"{cand}@gtp-center.ru"
            emails_ci.add(email)
            if rnd.random() < 0.05:            # «Иванов.А@...» — регистр важен в PostgreSQL, не важен в MS SQL
                email = email[0].upper() + email[1:]
        emp_id = str(uuid.UUID(int=rnd.getrandbits(128), version=4))
        rows.add("employee", employee_id=emp_id, personnel_no=pno, last_name=last, first_name=first,
                 middle_name=middle, birth_date=birth, hire_date=hire, position_id=pos_i + 1,
                 org_unit_id=unit, email=email, is_active=1 if rnd.random() < 0.95 else 0)
        employees.append(emp_id)
        kind = POSITIONS[pos_i][2]
        if kind == "M":
            metrologists.append(emp_id)
        if kind in ("W", "B", "M") and unit != a["root"]:
            staff_by_branch[bcode].append(emp_id)

        # телефоны (многозначный атрибут)
        phones = set()
        for _ in range(rnd.choices([1, 2, 3], weights=[5, 4, 1])[0]):
            phones.add(f"+79{rnd.randint(100000000, 999999999)}")
        for i, p in enumerate(sorted(phones)):
            rows.add("employee_phone", employee_id=emp_id, phone_no=p, phone_kind="M" if i == 0 else rnd.choice("WH"))

        # допуски с продлениями
        quals = rnd.sample([q[0] for q in QUALIFICATIONS], rnd.randint(1, 5))
        if kind == "M" and "METR" not in quals:
            quals.append("METR")
        for q in quals:
            issued = hire + timedelta(days=rnd.randint(10, 400))
            while issued < date(2026, 9, 30):
                expires = date(issued.year + validity[q], issued.month, min(issued.day, 28))
                cert = f"{q}-{issued.year}-{uuid.UUID(int=rnd.getrandbits(128)).hex[:10].upper()}"
                rows.add("employee_qualification", employee_id=emp_id, qualification_code=q,
                         issued_on=issued, expires_on=expires, certificate_no=cert)
                if expires > date(2026, 9, 30) or rnd.random() < 0.15:
                    break
                issued = expires - timedelta(days=rnd.randint(0, 30))

        # отсутствия без пересечений
        t = datetime(2024, 1, 1) + timedelta(days=rnd.randint(0, 60))
        for _ in range(rnd.randint(2, 6)):
            t = t + timedelta(days=rnd.randint(20, 180), hours=0)
            if t > datetime(2026, 12, 1):
                break
            length = rnd.choice([3, 5, 7, 14, 14, 21, 28])
            reason = rnd.choices(["VACATION", "SICK", "TRAINING", "TRIP"], weights=[6, 2, 2, 2])[0]
            ends = t + timedelta(days=length)
            rows.add("employee_absence", absence_id=len(rows.get("employee_absence", [])) + 1, employee_id=emp_id,
                     starts_at=t, ends_at=ends, reason=reason)
            t = ends
    if not metrologists:
        metrologists.append(employees[0])

    # --- назначения на наряды (наряды из системы A)
    for (oid, e, status, ps) in a["orders"]:
        bcode = a["facility_branch"][a["equipment_facility"][e]]
        pool = staff_by_branch[bcode]
        team = rnd.sample(pool, min(len(pool), 1 + rnd.choices([0, 1, 2, 3], weights=[3, 4, 2, 1])[0]))
        for i, emp in enumerate(team):
            rows.add("maint_assignment", order_id=oid, employee_id=emp, assignment_role="LEAD" if i == 0 else "MEMBER")

    # --- склады
    wid = 0
    wid += 1
    rows.add("warehouse", warehouse_id=wid, warehouse_code="WH-CENTR", warehouse_name="Центральный склад ЗИП",
             facility_id=None)
    ks_by_branch = defaultdict(list)
    for f, kind in a["facility_kind"].items():
        if kind == "KS":
            ks_by_branch[a["facility_branch"][f]].append(f)
    for bcode, bname, _, _ in BRANCHES:
        wid += 1
        rows.add("warehouse", warehouse_id=wid, warehouse_code=f"WH-{bcode}-1", warehouse_name=f"Склад {bname}",
                 facility_id=None)
        wid += 1
        rows.add("warehouse", warehouse_id=wid, warehouse_code=f"WH-{bcode}-KS", warehouse_name=f"Склад КС ({bname})",
                 facility_id=ks_by_branch[bcode][0])
    n_wh = wid

    # --- категории (hierarchyid)
    cat_id = {}
    for i, (path, name) in enumerate(CATEGORIES, 1):
        rows.add("part_category", category_id=i, category_node=path, category_name=name)
        cat_id[path] = i

    # --- запчасти
    n_parts = max(50, round(600 * scale))
    leaves = list(PART_TEMPLATES)
    part_nos = set()
    part_names = set()
    part_types = {}
    base_price = {}
    for pid in range(1, n_parts + 1):
        leaf = rnd.choice(leaves)
        tmpl, types = PART_TEMPLATES[leaf]
        while True:
            name = rnd.choice(tmpl).format(r=f"{rnd.choice('АБВГДЕКМНПРСТ')}{rnd.randint(10, 999)}-{rnd.randint(1, 99):02d}")
            if name not in part_names:
                part_names.add(name)
                break
        while True:
            pno = f"SP-{rnd.randint(100000, 999999)}"
            if pno not in part_nos:
                part_nos.add(pno)
                break
        specs = None
        if rnd.random() < 0.6:
            specs = json.dumps({"material": rnd.choice(["12Х18Н10Т", "Ст20", "латунь ЛС59", "PTFE", "NBR", "FKM"]),
                                "massKg": round(rnd.uniform(0.01, 25), 2),
                                "shelfLifeMonths": rnd.choice([12, 24, 36, 60])}, ensure_ascii=False)
        rows.add("spare_part", part_id=pid, part_no=pno, part_name=name, category_id=cat_id[leaf], specs=specs,
                 photo=None)
        part_types[pid] = rnd.sample(types, rnd.randint(1, min(3, len(types))))
        base_price[pid] = round(rnd.lognormvariate(7.5, 1.1), 2)
        for t in part_types[pid]:
            rows.add("part_compatibility", part_id=pid, equipment_type_id=a["type_id"][t])

    # --- остатки
    for w in range(1, n_wh + 1):
        for pid in sorted(rnd.sample(range(1, n_parts + 1), min(n_parts, round(n_parts * (0.6 if w == 1 else 0.35))))):
            mn = rnd.randint(2, 20)
            q = rnd.randint(0, mn - 1) if rnd.random() < 0.12 else rnd.randint(mn, mn * 10)
            rows.add("stock", warehouse_id=w, part_id=pid, quantity=q, min_quantity=mn,
                     updated_at=datetime(2026, rnd.randint(1, 9), rnd.randint(1, 28), rnd.randint(8, 18), rnd.randint(0, 59)))

    # --- поставщики и 5НФ-тройка
    n_sup = max(10, round(40 * scale))
    sup_names = set()
    inns = set()
    for sid in range(1, n_sup + 1):
        while True:
            nm = f"ООО «{rnd.choice(SUPPLIER_WORDS_A)}{rnd.choice(SUPPLIER_WORDS_B)}»"
            if nm not in sup_names:
                sup_names.add(nm)
                break
        while True:
            inn = inn10(rnd)
            if inn not in inns:
                inns.add(inn)
                break
        email = f"sales{sid}@{translit(nm[5:-1])}.ru" if rnd.random() < 0.8 else None
        rows.add("supplier", supplier_id=sid, supplier_name=nm, inn=inn, email=email)
    supplier_parts = defaultdict(list)
    for sid in range(1, n_sup + 1):
        for pid in sorted(rnd.sample(range(1, n_parts + 1), rnd.randint(20, min(80, n_parts)))):
            rows.add("supplier_part", supplier_id=sid, part_id=pid)
            supplier_parts[sid].append(pid)
        for f in sorted(rnd.sample(range(1, a["n_facilities"] + 1), rnd.randint(3, 12))):
            rows.add("supplier_facility", supplier_id=sid, facility_id=f)
    for pid in range(1, n_parts + 1):
        for f in sorted(rnd.sample(range(1, a["n_facilities"] + 1), rnd.randint(2, 8))):
            rows.add("part_facility", part_id=pid, facility_id=f)

    # --- закупки (строки — только из ассортимента поставщика)
    po_nos = set()
    n_po = max(50, round(900 * scale))
    for poid in range(1, n_po + 1):
        sid = rnd.randint(1, n_sup)
        ordered = datetime(2024, 1, 1, 9, tzinfo=MSK) + timedelta(days=rnd.randint(0, 1000), hours=rnd.randint(0, 8))
        status = ("DRAFT" if rnd.random() < 0.5 else "SENT") if ordered.date() > date(2026, 8, 15) else \
            rnd.choices(["RECEIVED", "CANCELLED", "SENT"], weights=[88, 7, 5])[0]
        po_no = f"PO-{ordered.year}-{poid:05d}"
        po_nos.add(po_no)
        rows.add("purchase_order", purchase_order_id=poid, po_no=po_no, supplier_id=sid,
                 warehouse_id=rnd.randint(1, n_wh), ordered_at=ordered, po_status=status)
        for ln, pid in enumerate(rnd.sample(supplier_parts[sid], rnd.randint(1, 6)), 1):
            rows.add("purchase_order_line", purchase_order_id=poid, line_number=ln, part_id=pid,
                     quantity=rnd.randint(1, 50), unit_price=round(base_price[pid] * rnd.uniform(0.85, 1.25), 2))
    return employees, metrologists



# --------------------------------------------------------------------------
# Телеметрия: поток строк measurement + тревоги (алгоритм = триггер тревог)
# --------------------------------------------------------------------------
def stream_measurements(sensors: list, step_min: int, seed: int, alarms: list):
    """Генератор (sensor_id, индекс шага, значение, качество). Тревоги
    дописываются в alarms по ходу — тем же правилом, что в триггере."""
    rnd = random.Random(seed + 101)
    steps = int((MEAS_TO - MEAS_FROM).total_seconds() // 60 // step_min)
    k_t = step_min / 240.0                      # доля «старого» 4-часового шага
    rho = 0.97 ** k_t                           # затухание дрейфа за шаг
    p_exc = 0.004 * k_t                         # вероятность выброса за шаг
    exc_len = max(1, round(1 / k_t))            # длительность выброса в шагах на 4 ч
    for (sid, model, installed, low, high, nominal, span) in sensors:
        phase = rnd.uniform(0, 2 * math.pi)
        drift = 0.0
        excursion = 0
        exc_sign = 1
        open_alarm = None
        sd_drift = span * 0.004 * math.sqrt(k_t)
        for k in range(steps):
            drift = rho * drift + rnd.gauss(0, sd_drift)
            if excursion == 0 and rnd.random() < p_exc:
                excursion = rnd.randint(1, 4) * exc_len
                exc_sign = rnd.choice([-1, 1])
            v = nominal + drift + span * 0.03 * math.sin(2 * math.pi * k * step_min / 1440 + phase) \
                + rnd.gauss(0, span * 0.015)
            if excursion:
                v += exc_sign * span * rnd.uniform(0.15, 0.25)
                excursion -= 1
            v = round(v, 3)
            r = rnd.random()
            q = "G" if r < 0.97 else ("U" if r < 0.99 else "B")
            yield sid, k, v, q
            kind = "LO" if (low is not None and v < low) else ("HI" if (high is not None and v > high) else None)
            if open_alarm and (kind is None or kind != open_alarm["alarm_kind"]):
                open_alarm["cleared_at"] = MEAS_FROM + timedelta(minutes=k * step_min)
                open_alarm = None
            if kind and open_alarm is None:
                open_alarm = dict(sensor_id=sid, raised_at=MEAS_FROM + timedelta(minutes=k * step_min),
                                  alarm_kind=kind, cleared_at=None)
                alarms.append(open_alarm)


# --------------------------------------------------------------------------
# Форматы значений для каждой СУБД
# --------------------------------------------------------------------------
def _hours(iso: str) -> int:                 # 'PT36H' -> 36
    return int(iso[2:-1])


def _hex(v: str) -> str:                     # '\x2550...' -> '2550...'
    return v[2:] if v.startswith("\\x") else v


def fmt_common(v, kind: str) -> str:
    if kind == "d":
        return (v.date() if isinstance(v, datetime) else v).isoformat()
    if kind in ("ts", "ts_utc"):
        return v.strftime("%Y-%m-%d %H:%M:%S")
    if kind == "float":
        return repr(round(v, 4))
    if kind == "num":
        return repr(v) if isinstance(v, float) else str(v)
    if kind == "money":
        return f"{v:.2f}"
    if kind == "bool":
        return "1" if v else "0"
    return str(v)


def fmt_ora(v, kind: str):
    """SQL*Loader: CSV в UTF-8, пустое поле = NULL."""
    if v is None:
        return None
    if kind == "tstz":
        s = v.astimezone(MSK).strftime("%Y-%m-%d %H:%M:%S%z")
        return s[:-2] + ":" + s[-2:]          # +0300 -> +03:00
    if kind == "interval":
        return v                                # 'PT36H' -> TO_DSINTERVAL
    if kind == "blobhex":
        return _hex(v)
    if kind == "d":                             # Oracle DATE всегда с временем — формат, проверенный ранее
        return fmt_common(v, kind) + " 00:00:00"
    return fmt_common(v, kind)


def _my_escape(s: str) -> str:
    return s.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n").replace("\r", "\\r")


def fmt_my(v, kind: str) -> str:
    """LOAD DATA: TAB, NULL = \\N, спецсимволы экранируются обратной косой чертой."""
    if v is None:
        return "\\N"
    if kind == "tstz":                          # MySQL TIMESTAMP хранит UTC, сессия в UTC
        return v.astimezone(timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
    if kind == "interval":                      # TIME допускает больше 24 ч: '36:00:00'
        return f"{_hours(v)}:00:00"
    if kind == "blobhex":
        return _hex(v)                          # SET col = UNHEX(@col)
    return _my_escape(fmt_common(v, kind))


def fmt_ms(v, kind: str) -> str:
    """BULK INSERT: UTF-16LE, TAB, пустое поле = NULL (KEEPNULLS)."""
    if v is None:
        return ""
    if kind == "tstz":
        s = v.astimezone(MSK).strftime("%Y-%m-%dT%H:%M:%S%z")
        return s[:-2] + ":" + s[-2:]
    if kind == "interval":                      # в SQL Server нет интервала: минуты
        return str(_hours(v) * 60)
    if kind == "blobhex":
        return _hex(v)                          # CONVERT(varbinary(max), hex, 2)
    s = fmt_common(v, kind)
    if any(ch in s for ch in "\t\r\n"):
        raise AssertionError(f"табуляция/перевод строки в значении: {s!r}")
    return s


class Sinks:
    """Три файла на таблицу: Oracle CSV, MySQL TSV, MS SQL TSV (UTF-16LE)."""

    def __init__(self, out: Path):
        self.out = out
        for d in ("oracle/csv", "mysql", "mssql"):
            (out / d).mkdir(parents=True, exist_ok=True)

    def open(self, t: T):
        names = [c.name for c in t.cols]
        self.t = t
        self.kinds = [c.kind for c in t.cols]
        self.f_ora = (self.out / "oracle" / "csv" / f"{t.name}.csv").open("w", newline="", encoding="utf-8")
        self.w_ora = csv.writer(self.f_ora, quoting=csv.QUOTE_MINIMAL, lineterminator="\n")
        self.w_ora.writerow(names)
        self.f_my = (self.out / "mysql" / f"{t.name}.tsv").open("w", newline="", encoding="utf-8")
        self.f_my.write("\t".join(names) + "\n")
        # Только LF: в режиме widechar ROWTERMINATOR '\n' отрезает лишь LF (CR остался бы в данных)
        self.f_ms = (self.out / "mssql" / f"{t.name}.tsv").open("w", newline="", encoding="utf-16-le")
        self.f_ms.write("\ufeff" + "\t".join(c.ms for c in t.cols) + "\n")   # BOM FF FE обязателен
        self.n = 0

    def row(self, r: dict):
        vals = [r.get(c.name) for c in self.t.cols]
        ora = []
        for v, k in zip(vals, self.kinds):
            s = fmt_ora(v, k)
            if s == "":
                raise AssertionError(f"{self.t.name}: пустая строка (в Oracle это NULL!)")
            ora.append("" if s is None else s)
        self.w_ora.writerow(ora)
        self.f_my.write("\t".join(fmt_my(v, k) for v, k in zip(vals, self.kinds)) + "\n")
        self.f_ms.write("\t".join(fmt_ms(v, k) for v, k in zip(vals, self.kinds)) + "\n")
        self.n += 1

    def raw(self, ora: str, my: str, ms: str, n: int):
        """Быстрый путь для measurement: готовые пачки строк."""
        self.f_ora.write(ora)
        self.f_my.write(my)
        self.f_ms.write(ms)
        self.n += n

    def close(self) -> int:
        for f in (self.f_ora, self.f_my, self.f_ms):
            f.close()
        return self.n


def write_measurements(sinks: Sinks, a: dict, step_min: int, seed: int) -> list:
    t0 = time.time()
    alarms: list = []
    steps = int((MEAS_TO - MEAS_FROM).total_seconds() // 60 // step_min)
    stamps = [(MEAS_FROM + timedelta(minutes=k * step_min)).strftime("%Y-%m-%d %H:%M:%S") for k in range(steps)]
    sinks.open(BY_NAME["measurement"])
    buf, n = [], 0
    for sid, k, v, q in stream_measurements(a["sensors"], step_min, seed, alarms):
        buf.append(f"{sid}\t{stamps[k]}\t{v!r}\t{q}\n")
        if len(buf) >= 200_000:
            my = "".join(buf)
            sinks.raw(my.replace("\t", ","), my, my, len(buf))
            if n // 2_000_000 != (n + len(buf)) // 2_000_000:
                done = f"{(n + len(buf)) // 2_000_000 * 2_000_000:,d}".replace(",", " ")
                print(f"    … measurement: {done} строк, {time.time() - t0:.0f} с", flush=True)
            n += len(buf)
            buf.clear()
    if buf:
        my = "".join(buf)
        sinks.raw(my.replace("\t", ","), my, my, len(buf))
    total = sinks.close()
    print(f"    … measurement: {total:,d}".replace(",", " ") + f" строк — готово, {time.time() - t0:.0f} с")
    return alarms


# --------------------------------------------------------------------------
# Скрипты загрузки
# --------------------------------------------------------------------------
# Столбцы, которые в Oracle объявлены DATE (дата + время), а не TIMESTAMP
ORA_DATE_TS = {("maint_order", "planned_start"), ("employee_absence", "starts_at"), ("employee_absence", "ends_at")}


def ora_field(t: T, c) -> str:
    n = c.name
    if c.kind == "d":
        return f'{n} DATE "YYYY-MM-DD HH24:MI:SS"'
    if c.kind in ("ts", "ts_utc"):
        if (t.name, n) in ORA_DATE_TS:
            return f'{n} DATE "YYYY-MM-DD HH24:MI:SS"'
        return f'{n} TIMESTAMP "YYYY-MM-DD HH24:MI:SS"'
    if c.kind == "tstz":
        return f'{n} TIMESTAMP WITH TIME ZONE "YYYY-MM-DD HH24:MI:SSTZH:TZM"'
    if c.kind == "interval":
        return f'{n} CHAR(30) "TO_DSINTERVAL(:{n})"'
    # SQL*Loader запрещает SQL-выражения для XMLTYPE и LOB-столбцов (SQL*Loader-309):
    # XML грузится как текст напрямую, двоичные данные — через staging-таблицу (см. load.sh)
    if c.kind == "blobhex":
        return f"{n} FILLER CHAR(4000)"
    if c.kind in ("clob", "json", "xml"):
        return f"{n} CHAR(32000)"
    return f"{n} CHAR(4000)"


def write_oracle(out: Path):
    ctl_dir = out / "oracle" / "ctl"
    ctl_dir.mkdir(parents=True, exist_ok=True)
    for t in DATA_TABLES:
        direct = t.name == "measurement"
        opts = ("OPTIONS (SKIP=1, DIRECT=TRUE, ERRORS=0)" if direct else
                "OPTIONS (SKIP=1, ROWS=5000, BINDSIZE=20000000, READSIZE=20000000, ERRORS=0)")
        reenable = "\nREENABLE DISABLED_CONSTRAINTS" if direct else ""
        fields = ",\n  ".join(ora_field(t, c) for c in t.cols)
        (ctl_dir / f"{t.name}.ctl").write_text(
            f"{opts}\nLOAD DATA\nCHARACTERSET AL32UTF8\nINFILE 'csv/{t.name}.csv'\n"
            f"BADFILE 'log/{t.name}.bad'\nAPPEND\nINTO TABLE {t.ora_name}{reenable}\n"
            f"FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '\"'\nTRAILING NULLCOLS\n(\n  {fields}\n)\n",
            encoding="utf-8")
    # Двоичные данные: hex-строка из того же CSV -> staging -> TO_BLOB(HEXTORAW(...))
    blob_sql = []
    for t in [t for t in DATA_TABLES if any(c.kind == "blobhex" for c in t.cols)]:
        key = t.pk[0]
        bcols = [c.name for c in t.cols if c.kind == "blobhex"]
        flds = ",\n  ".join(f"{c.name} CHAR(4000)" if (c.name == key or c.kind == "blobhex") else
                             f"{c.name} FILLER CHAR(32000)" for c in t.cols)
        (ctl_dir / f"{t.name}__blob.ctl").write_text(
            f"OPTIONS (SKIP=1, ERRORS=0)\nLOAD DATA\nCHARACTERSET AL32UTF8\nINFILE 'csv/{t.name}.csv'\n"
            f"BADFILE 'log/{t.name}__blob.bad'\nAPPEND\nINTO TABLE STG_{t.ora_name}_BLOB\n"
            f"FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '\"'\nTRAILING NULLCOLS\n(\n  {flds}\n)\n",
            encoding="utf-8")
        cols_ddl = ", ".join(f"{b} VARCHAR2(4000)" for b in bcols)
        sets = ", ".join(f"t.{b} = TO_BLOB(HEXTORAW(s.{b}))" for b in bcols)
        cond = " OR ".join(f"s.{b} IS NOT NULL" for b in bcols)
        blob_sql.append(dict(
            create=f"DROP TABLE IF EXISTS STG_{t.ora_name}_BLOB PURGE;\n"
                   f"CREATE TABLE STG_{t.ora_name}_BLOB ({key} NUMBER(12) PRIMARY KEY, {cols_ddl});",
            merge=f"MERGE INTO {t.ora_name} t USING (SELECT * FROM STG_{t.ora_name}_BLOB s WHERE {cond}) s\n"
                  f"   ON (t.{key} = s.{key})\n WHEN MATCHED THEN UPDATE SET {sets};\n"
                  f"COMMIT;\nDROP TABLE STG_{t.ora_name}_BLOB PURGE;",
            name=t.name))
    blob_create = "\n".join(b["create"] for b in blob_sql)
    blob_load = "\n".join(f'echo "== {b["name"]} (двоичные данные)"\n'
                           f'sqlldr userid="$ORA_CONN" control="ctl/{b["name"]}__blob.ctl" '
                           f'log="log/{b["name"]}__blob.log" silent=header,feedback'
                           for b in blob_sql)
    blob_merge = "\n".join(b["merge"] for b in blob_sql)
    names = " ".join(t.name for t in DATA_TABLES)
    disable = "\n".join(f"ALTER TABLE {t.ora_name} DISABLE ALL TRIGGERS;" for t in DATA_TABLES)
    (out / "oracle" / "load.sh").write_text(f"""#!/usr/bin/env bash
# Загрузка синтетических данных в Oracle (схема KIPIA) через SQL*Loader.
# Запуск из каталога data/oracle:  ORA_CONN=kipia/Kipia_2026@//localhost:1521/FREEPDB1 ./load.sh
set -euo pipefail
cd "$(dirname "$0")"
: "${{ORA_CONN:=kipia/Kipia_2026@//localhost:1521/FREEPDB1}}"
# Десятичная точка и UTF-8 не зависят от локали клиента
export NLS_LANG=AMERICAN_AMERICA.AL32UTF8
export NLS_NUMERIC_CHARACTERS='.,'
mkdir -p log
sqlplus -s "$ORA_CONN" <<'SQL'
WHENEVER SQLERROR EXIT SQL.SQLCODE
{disable}
{blob_create}
EXIT
SQL
for t in {names}; do
  echo "== $t"
  if ! sqlldr userid="$ORA_CONN" control="ctl/$t.ctl" log="log/$t.log" silent=header,feedback; then
    echo "!!! SQL*Loader: ошибка при загрузке $t. Журнал data/oracle/log/$t.log (конец):"
    tail -n 25 "log/$t.log"
    [[ -s "log/$t.bad" ]] && {{ echo "--- первая отклонённая строка (log/$t.bad):"; head -n 1 "log/$t.bad"; }}
    exit 1
  fi
done
{blob_load}
sqlplus -s "$ORA_CONN" <<'SQL'
WHENEVER SQLERROR EXIT SQL.SQLCODE
{blob_merge}
EXIT
SQL
sqlplus -s "$ORA_CONN" @../../source/oracle/04_post_load.sql
""", encoding="utf-8")
    (out / "oracle" / "load.sh").chmod(0o755)


def write_mysql(out: Path, data_dir: str):
    parts = ["-- Загрузка синтетических данных в MySQL (база kipia). Сгенерировано generate.py.",
             f"-- Файлы должны быть доступны серверу по пути {data_dir} (secure_file_priv).",
             "USE kipia;",
             "SET NAMES utf8mb4;",
             "SET time_zone = '+00:00';          -- DATETIME измерений и TIMESTAMP хранятся в UTC",
             "SET foreign_key_checks = 0;        -- порядок загрузки не важен; FK проверяет 10_precheck.sql",
             "SET unique_checks = 0;",
             "SET sql_mode = 'STRICT_ALL_TABLES,NO_ZERO_DATE,NO_ZERO_IN_DATE,ERROR_FOR_DIVISION_BY_ZERO';"]
    for t in DATA_TABLES:
        cols, sets = [], []
        for c in t.cols:
            if c.kind == "blobhex":
                cols.append(f"@{c.name}")
                sets.append(f"{c.name} = UNHEX(@{c.name})")
            else:
                cols.append(c.name)
        parts.append(f"SELECT '== {t.name}' AS '';")
        parts.append(f"LOAD DATA INFILE '{data_dir}/{t.name}.tsv' INTO TABLE {t.my_name}\n"
                     f"  CHARACTER SET utf8mb4\n"
                     f"  FIELDS TERMINATED BY '\\t' ESCAPED BY '\\\\' LINES TERMINATED BY '\\n'\n"
                     f"  IGNORE 1 LINES\n  ({', '.join(cols)})"
                     + (f"\n  SET {', '.join(sets)}" if sets else "") + ";")
        parts.append("SELECT ROW_COUNT() AS rows_loaded;")
        parts.append("SHOW WARNINGS LIMIT 5;")
    parts += ["SET foreign_key_checks = 1;", "SET unique_checks = 1;", "ANALYZE TABLE "
              + ", ".join(t.my_name for t in DATA_TABLES) + ";"]
    (out / "mysql" / "load.sql").write_text("\n".join(parts) + "\n", encoding="utf-8")


def write_mssql(out: Path, data_dir: str):
    parts = ["/* Загрузка синтетических данных в MS SQL (база Kipia). Сгенерировано generate.py.",
             "   Файлы должны быть доступны серверу по пути " + data_dir + " */",
             "USE Kipia;", "SET NOCOUNT ON;",
             "SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON; SET ANSI_PADDING ON; SET ANSI_WARNINGS ON;",
             "SET ARITHABORT ON; SET CONCAT_NULL_YIELDS_NULL ON;  -- нужны для таблиц с фильтрованными индексами", "GO",
             "-- Представление для загрузки сотрудников мимо вычисляемого FullName и rowversion",
             "CREATE OR ALTER VIEW dbo.vEmployeeLoad AS",
             "SELECT " + ", ".join(f"[{c.ms}]" for c in BY_NAME["employee"].cols) + " FROM dbo.Employee;", "GO"]
    # UTF-16 с BOM, разделитель — табуляция, без кавычек; CHECK_CONSTRAINTS — ограничения
    # (включая FK) проверяются, и SQL Server оставляет их «доверенными»
    base = ("DATAFILETYPE = 'widechar', FIRSTROW = 2, FIELDTERMINATOR = '\\t', "
            "ROWTERMINATOR = '\\n', KEEPNULLS, CHECK_CONSTRAINTS")
    for t in DATA_TABLES:
        f = f"{data_dir}/{t.name}.tsv"
        parts.append(f"PRINT N'== {t.ms}';")
        tmp_cols = None
        if t.name == "part_category":
            tmp_cols = {"category_node": "varchar(100)"}
            conv = {"category_node": "hierarchyid::Parse(CategoryNode)"}
        elif t.name == "calibration":
            tmp_cols = {"certificate_scan": "varchar(max)"}
            conv = {"certificate_scan": "CONVERT(varbinary(max), CertificateScan, 2)"}
        if tmp_cols is not None:
            # hierarchyid и varbinary из текста BULK INSERT не разбирает: через временную таблицу
            ddl = ", ".join(f"[{c.ms}] {tmp_cols.get(c.name, 'nvarchar(4000)')}" for c in t.cols)
            sel = ", ".join(conv.get(c.name, f"[{c.ms}]") for c in t.cols)
            names = ", ".join(f"[{c.ms}]" for c in t.cols)
            parts += [f"CREATE TABLE #{t.ms} ({ddl});",
                      f"BULK INSERT #{t.ms} FROM '{f}' WITH ({base}, TABLOCK);",
                      f"SET IDENTITY_INSERT {t.ms_name} ON;",
                      f"INSERT INTO {t.ms_name} ({names}) SELECT {sel} FROM #{t.ms};",
                      "PRINT CONCAT(N'rows: ', @@ROWCOUNT);",
                      f"SET IDENTITY_INSERT {t.ms_name} OFF;",
                      f"DROP TABLE #{t.ms};"]
        else:
            target = "dbo.vEmployeeLoad" if t.name == "employee" else t.ms_name
            opts = base
            if t.name != "employee":
                opts += ", TABLOCK"                     # TABLOCK — только для таблиц, не для представления
            if t.name == "measurement":
                opts += ", ORDER (SensorId ASC, MeasuredAt ASC)"   # данные отсортированы как кластерный ключ
            if t.identity:
                opts += ", KEEPIDENTITY"
            parts.append(f"BULK INSERT {target} FROM '{f}' WITH ({opts});")
            parts.append("PRINT CONCAT(N'rows: ', @@ROWCOUNT);")   # число строк — для сводки в терминале
        if t.identity:
            parts.append(f"DBCC CHECKIDENT ('{t.ms_name}', RESEED) WITH NO_INFOMSGS;")
        parts.append("GO")
    parts += ["DROP VIEW dbo.vEmployeeLoad;", "GO",
              "-- Все ограничения должны остаться доверенными (is_not_trusted = 0)",
              "SELECT 'FK' AS kind, COUNT(*) AS untrusted FROM sys.foreign_keys WHERE is_not_trusted = 1",
              "UNION ALL SELECT 'CHECK', COUNT(*) FROM sys.check_constraints WHERE is_not_trusted = 1;",
              "EXEC sp_updatestats;", "GO"]
    (out / "mssql" / "load.sql").write_text("\n".join(parts) + "\n", encoding="utf-8")


def write_pg_reference(out: Path):
    """Эталонная загрузка тех же данных прямо в целевую PostgreSQL (из файлов MySQL):
    проверка, что целевая схема принимает данные без нарушения ограничений."""
    import sys
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "migration" / "common"))
    from stage_sql import select_from_stage   # noqa: E402
    d = out / "postgresql"
    d.mkdir(parents=True, exist_ok=True)
    lines = ["-- Эталонная загрузка в целевую PostgreSQL (без участия исходных СУБД).",
             "-- Запуск из каталога data/:  psql -d kipia_mysql -v ON_ERROR_STOP=1 -f postgresql/load_reference.sql",
             "\\set ON_ERROR_STOP on",
             "SET timezone = 'UTC';",
             "CALL migr.set_triggers('kipia', false);",
             "BEGIN;"]
    for t in DATA_TABLES:
        cols = ", ".join(f"{c.name} text" for c in t.cols)
        lines.append(f"\\echo == {t.pg_name}")
        lines.append(f"CREATE TEMP TABLE s_{t.name} ({cols}) ON COMMIT DROP;")
        lines.append(f"\\copy s_{t.name} FROM 'mysql/{t.name}.tsv' WITH (FORMAT text, HEADER true)")
        lines.append(select_from_stage(t, "text", f"s_{t.name}") + ";")
    lines += ["COMMIT;", "CALL migr.set_triggers('kipia', true);",
              "CALL migr.post_load();",
              "SELECT * FROM migr.check_foreign_keys() WHERE orphans > 0;"]
    (d / "load_reference.sql").write_text("\n".join(lines) + "\n", encoding="utf-8")


# --------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--meas-minutes", type=int, default=24,
                    help="шаг телеметрии, минут: 24 -> ~10 млн строк, 240 -> ~1 млн (быстрая проверка)")
    ap.add_argument("--scale", type=float, default=1.0, help="множитель справочного объёма (оборудование, склад)")
    ap.add_argument("--employees", type=int, default=420)
    ap.add_argument("--seed", type=int, default=2026)
    ap.add_argument("--out", default=str(Path(__file__).resolve().parent.parent / "data"))
    ap.add_argument("--mysql-dir", default="/opt/kipia/data/mysql", help="путь к файлам внутри контейнера MySQL")
    ap.add_argument("--mssql-dir", default="/opt/kipia/data/mssql", help="путь к файлам внутри контейнера MS SQL")
    args = ap.parse_args()

    t0 = time.time()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    rnd = random.Random(args.seed)
    rows = Rows()

    # Поверки ссылаются на сотрудников, а сотрудники — на подразделения и наряды.
    # Разрываем цикл: GUID поверителей выдаются заранее, генерируется блок A,
    # затем B, и первым метрологам из B присваиваются заранее выданные GUID.
    rnd_emp = random.Random(args.seed + 7)
    metrologist_ids = [str(uuid.UUID(int=rnd_emp.getrandbits(128), version=4)) for _ in range(12)]
    a = gen_system_a(rnd, rows, args.scale, {}, metrologist_ids)
    employees, metrologists = gen_system_b(rnd, rows, args.scale, a, args.employees)
    met_rows = [r for r in rows["employee"] if r["employee_id"] in set(metrologists)]
    if len(met_rows) < len(metrologist_ids):
        raise SystemExit("Слишком мало метрологов — увеличьте --employees")
    remap = {r["employee_id"]: new_id for r, new_id in zip(met_rows, metrologist_ids)}
    for tname in ("employee", "employee_phone", "employee_qualification", "employee_absence", "maint_assignment"):
        for r in rows[tname]:
            if r["employee_id"] in remap:
                r["employee_id"] = remap[r["employee_id"]]

    # ---- проверки ключей (то, что гарантирует СУБД, проверяем заранее)
    for t in DATA_TABLES:
        if t.name not in ("measurement", "alarm_event"):
            check_unique(rows[t.name], tuple(t.pk), t.name)
    extra_unique = [("org_unit", ("unit_code",)), ("org_unit", ("parent_id", "unit_name")),
                    ("facility", ("facility_code",)), ("facility", ("latitude", "longitude")),
                    ("equipment_model", ("manufacturer_id", "model_name")), ("equipment", ("model_id", "serial_no")),
                    ("sensor", ("tag",)), ("valve", ("tag",)), ("calibration", ("certificate_no",)),
                    ("calibration", ("sensor_id", "calibrated_on")), ("maint_order", ("order_no",)),
                    ("employee", ("personnel_no",)), ("employee_qualification", ("certificate_no",)),
                    ("employee_absence", ("employee_id", "starts_at")), ("warehouse", ("warehouse_code",)),
                    ("part_category", ("category_node",)), ("part_category", ("category_name",)),
                    ("spare_part", ("part_no",)), ("supplier", ("supplier_name",)), ("supplier", ("inn",)),
                    ("purchase_order", ("po_no",)), ("purchase_order_line", ("purchase_order_id", "part_id"))]
    for tname, cols in extra_unique:
        check_unique(rows[tname], cols, tname)
    emails = [r["email"].lower() for r in rows["employee"] if r["email"]]
    assert len(emails) == len(set(emails)), "e-mail не уникален без учёта регистра"
    leads = [r["order_id"] for r in rows["maint_assignment"] if r["assignment_role"] == "LEAD"]
    assert len(leads) == len(set(leads)), "больше одного LEAD на наряд"

    sinks = Sinks(out)
    counts = {}
    for t in DATA_TABLES:
        if t.name == "measurement":
            rows["alarm_event"] = write_measurements(sinks, a, args.meas_minutes, args.seed)
            counts[t.name] = sinks.n
            continue
        sinks.open(t)
        for r in rows.get(t.name, []):
            sinks.row(r)
        counts[t.name] = sinks.close()
    for t in TABLES:
        if t.log:
            counts[t.name] = 0
    write_oracle(out)
    write_mysql(out, args.mysql_dir)
    write_mssql(out, args.mssql_dir)
    write_pg_reference(out)
    (out / "counts.json").write_text(json.dumps(dict(meas_minutes=args.meas_minutes, seed=args.seed,
                                                     counts=counts), ensure_ascii=False, indent=1),
                                     encoding="utf-8")

    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "migration" / "common"))
    import pretty
    print(pretty.table_summary(
        f"Сгенерировано (seed {args.seed}, шаг телеметрии {args.meas_minutes} мин)",
        [(t.name, counts[t.name]) for t in TABLES], top=6, with_time=False,
        note=f"время генерации {time.time() - t0:.0f} с · файлы: data/oracle/csv, data/mysql, data/mssql"))


if __name__ == "__main__":
    main()
