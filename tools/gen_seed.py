#!/usr/bin/env python3
"""Generates sql/06_seed.sql — sample data for Ladin Tickets, 1 January - 31 December 2026.

    python3 tools/gen_seed.py            (writes sql/06_seed.sql)

Deterministic (fixed random seed), so the file is reproducible.

How consistency is guaranteed
  * Seats are chosen by simulating every performance in time order: a seat can only be held
    when no other booking holds it at that moment, so a seat is never held/sold twice (BR1).
    Seats of EXPIRED / CANCELLED bookings are released and can be booked again later.
  * Every status change is written as a seat_status_history row, in time order, with the correct
    old status (BR6). The current seat_status and seats_remaining are then derived from the
    latest history row in SQL at the end of the seed.
  * Booking amounts follow BR9 exactly (Decimal arithmetic, half-up rounding like PostgreSQL).
  * Nothing happens before what it depends on: customer created < hold < confirmation < payment,
    cancellation < refund, hold < performance start, check-in within the performance window.
  * The data snapshot is SNAPSHOT (26 Dec 2026, 23:00): every booking, payment, refund and
    check-in happened before it. Performances after it (27-31 Dec) have open bookings only.
"""
from __future__ import annotations

import math
import random
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from decimal import ROUND_HALF_UP, Decimal
from pathlib import Path

R = random.Random(351)
TZ = timezone(timedelta(hours=3))                       # Europe/Istanbul, no DST since 2016
YEAR_START = datetime(2026, 1, 1, 9, 0, tzinfo=TZ)
SNAPSHOT = datetime(2026, 12, 26, 23, 0, tzinfo=TZ)
OUT = Path(__file__).resolve().parent.parent / "sql" / "06_seed.sql"

CENT = Decimal("0.01")


def money(x) -> Decimal:
    return Decimal(x).quantize(CENT, rounding=ROUND_HALF_UP)


def ts(d: datetime) -> str:
    return d.astimezone(TZ).strftime("%Y-%m-%d %H:%M:%S+03")


def q(v) -> str:
    """SQL literal."""
    if v is None:
        return "NULL"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, Decimal)):
        return str(v)
    if isinstance(v, datetime):
        return f"'{ts(v)}'"
    if isinstance(v, date):
        return f"'{v.isoformat()}'"
    return "'" + str(v).replace("'", "''") + "'"


def init_at(starts: datetime) -> datetime:
    """Time the seat map of a performance is created (same formula as in the SQL INIT step)."""
    return max(YEAR_START, starts - timedelta(days=90))


# ----------------------------------------------------------------------------------------------
# Reference data
# ----------------------------------------------------------------------------------------------
CATEGORIES = [(1, "VIP", "VIP", 1), (2, "CAT1", "Category 1", 2),
              (3, "CAT2", "Category 2", 3), (4, "CAT3", "Category 3", 4)]

VENUES = [  # id, name, city, address, is_partner, [(hall name, hall type)]
    (1, "Ladin Sahne Maslak", "Istanbul", "Büyükdere Cad. No:255, Maslak, Sarıyer", False,
     [("Büyük Salon", "CONCERT"), ("Stüdyo Sahne", "THEATRE")]),
    (2, "Odunpazarı Kültür Merkezi", "Eskişehir", "Atatürk Bulvarı No:41, Odunpazarı", True,
     [("Ana Sahne", "THEATRE"), ("Sinema 1", "FILM")]),
    (3, "Ankara Kongre ve Sanat Merkezi", "Ankara", "Mevlana Bulvarı No:182, Çankaya", False,
     [("Konser Salonu", "CONCERT"), ("Sinema Salonu", "FILM")]),
    (4, "Kordon Sahnesi", "Izmir", "Atatürk Cad. No:118, Alsancak, Konak", True,
     [("Kordon Salonu", "CONCERT"), ("Oda Tiyatrosu", "THEATRE")]),
    (5, "Nilüfer Kültür Merkezi", "Bursa", "Odunluk Mah. Akademi Cad. No:7, Nilüfer", True,
     [("Tiyatro Salonu", "THEATRE"), ("Sinema Salonu", "FILM")]),
    (6, "Lara Sanat Evi", "Antalya", "Güzeloba Mah. Lara Cad. No:302, Muratpaşa", False,
     [("Konser Salonu", "CONCERT"), ("Sinema 2", "FILM")]),
]

# section layouts per hall type: (code, name, category_id, rows, seats per row)
LAYOUT = {
    "CONCERT": [("BOX", "Loca", 1, 2, 10), ("PAR", "Parter", 2, 8, 18),
                ("BAL", "Balkon", 3, 6, 17), ("GAL", "Galeri", 4, 4, 15)],
    "THEATRE": [("BOX", "Loca", 1, 2, 6), ("PAR", "Parter", 2, 8, 14), ("BAL", "Balkon", 3, 5, 12)],
    "THEATRE_BIG": [("BOX", "Loca", 1, 2, 6), ("PAR", "Parter", 2, 8, 14),
                    ("BAL", "Balkon", 3, 5, 12), ("GAL", "Galeri", 4, 3, 10)],
    "FILM": [("PRE", "Premium", 2, 2, 10), ("SAL", "Salon", 3, 8, 12)],
}

ORGANIZERS = [  # name, kind, city, commission %, yearly fee
    ("Anadolu Sahne Yapım", "PRODUCTION_COMPANY", "Istanbul", "12.50", 240000),
    ("Perde Arkası Tiyatro Yapım", "PRODUCTION_COMPANY", "Ankara", "11.00", 180000),
    ("Ege Sahne Sanatları", "PRODUCTION_COMPANY", "Izmir", "10.00", 150000),
    ("Boğaziçi Konser Organizasyon", "CONCERT_PROMOTER", "Istanbul", "15.00", 420000),
    ("Kuzey Işığı Prodüksiyon", "CONCERT_PROMOTER", "Istanbul", "14.00", 360000),
    ("Akdeniz Canlı Müzik", "CONCERT_PROMOTER", "Antalya", "13.50", 210000),
    ("Ritim Etkinlik", "CONCERT_PROMOTER", "Ankara", "16.00", 300000),
    ("Kadraj Film Dağıtım", "FILM_DISTRIBUTOR", "Istanbul", "9.00", 120000),
    ("Mavi Perde Film", "FILM_DISTRIBUTOR", "Istanbul", "8.50", 135000),
    ("Sinematek Dağıtım", "FILM_DISTRIBUTOR", "Izmir", "10.50", 160000),
]

CONCERTS = [  # title, artist, genre, organizer index
    ("Kuzey Rüzgarı Kış Turnesi", "Kuzey Rüzgarı", "Rock", 3),
    ("Ece Arslan Quartet", "Ece Arslan Quartet", "Jazz", 4),
    ("Anadolu Senfonik Gece", "Anadolu Oda Orkestrası", "Classical", 6),
    ("Mavi Liman Akustik", "Mavi Liman", "Pop", 5),
    ("Deniz Kaya Canlı", "Deniz Kaya", "Pop", 3),
    ("Tuna Yıldız & Grup Sırdaş", "Tuna Yıldız", "Folk", 6),
    ("Gece Treni 20. Yıl", "Gece Treni", "Rock", 4),
    ("Selin Aydın Piyano Resitali", "Selin Aydın", "Classical", 6),
    ("Bozkır Blues Band", "Bozkır Blues Band", "Blues", 5),
    ("Arda Demir Elektronik", "Arda Demir", "Electronic", 4),
    ("İstanbul Tango Orkestrası", "İstanbul Tango Orkestrası", "Tango", 3),
    ("Karadeniz Ezgileri", "Hamsi Kemençe Topluluğu", "Folk", 5),
    ("Yaz Sonu Rock Gecesi", "Paslı Teller", "Rock", 6),
    ("Leyla Eren Jazz Trio", "Leyla Eren Trio", "Jazz", 4),
    ("Yılbaşı Gala Konseri", "Anadolu Oda Orkestrası", "Classical", 3),
]
PLAYS = [  # title, playwright, director, age limit, organizer index
    ("Hamlet", "William Shakespeare", "Ayşe Demir", 12, 0),
    ("Cimri", "Molière", "Kerem Aksoy", 7, 1),
    ("Martı", "Anton Çehov", "Zeynep Yalçın", 12, 2),
    ("Bir Yaz Gecesi Rüyası", "William Shakespeare", "Murat Kılıç", 7, 0),
    ("Bebek Evi", "Henrik Ibsen", "Elif Tunç", 12, 1),
    ("Vişne Bahçesi", "Anton Çehov", "Ayşe Demir", 12, 2),
    ("Kral Lear", "William Shakespeare", "Hakan Öztürk", 15, 0),
    ("Tartuffe", "Molière", "Kerem Aksoy", 12, 1),
    ("Vatan Yahut Silistre", "Namık Kemal", "Burak Şen", 12, 2),
    ("Hisse-i Şayia", "Abdülhak Hamit Tarhan", "Gül Arıkan", 12, 0),
    ("Romeo ve Juliet", "William Shakespeare", "Zeynep Yalçın", 12, 1),
    ("Hayalet", "Henrik Ibsen", "Hakan Öztürk", 15, 2),
    ("Üç Kız Kardeş", "Anton Çehov", "Elif Tunç", 12, 0),
    ("Kısasa Kısas", "William Shakespeare", "Murat Kılıç", 15, 1),
    ("Hastalık Hastası", "Molière", "Burak Şen", 7, 2),
]
FILMS = [  # title, language, subtitled, duration, organizer index
    ("Sessiz Vadi", "tr", False, 112, 7), ("The Northern Line", "en", True, 124, 8),
    ("Kırmızı Bisiklet", "tr", False, 98, 9), ("Le Dernier Été", "fr", True, 105, 8),
    ("Rüzgârın Kızı", "tr", False, 131, 7), ("Midnight Harbour", "en", True, 118, 9),
    ("Taş Köprü", "tr", False, 102, 7), ("La Casa Azul", "es", True, 109, 8),
    ("Uzak Kıyılar", "tr", False, 127, 9), ("Paper Lanterns", "en", True, 96, 8),
]

FIRST = ["Ayşe", "Mehmet", "Fatma", "Mustafa", "Emine", "Ahmet", "Hatice", "Ali", "Zeynep", "Hüseyin",
         "Elif", "Hasan", "Merve", "İbrahim", "Esra", "Murat", "Büşra", "Emre", "Selin", "Can",
         "Deniz", "Burak", "Ece", "Kerem", "Gizem", "Oğuz", "Derya", "Serkan", "Pınar", "Cem",
         "Tuğba", "Onur", "Gamze", "Barış", "İrem", "Kaan", "Sena", "Yusuf", "Melis", "Arda",
         "Nazlı", "Tolga", "Damla", "Eren", "Ceren", "Umut", "Yasemin", "Volkan", "Aslı", "Berk"]
LAST = ["Yılmaz", "Kaya", "Demir", "Şahin", "Çelik", "Yıldız", "Yıldırım", "Öztürk", "Aydın", "Özdemir",
        "Arslan", "Doğan", "Kılıç", "Aslan", "Çetin", "Kara", "Koç", "Kurt", "Özkan", "Şimşek",
        "Polat", "Korkmaz", "Erdoğan", "Güneş", "Aksoy", "Tekin", "Bulut", "Ünal", "Güler", "Ateş",
        "Taş", "Uçar", "Turan", "Eren", "Kaplan", "Avcı", "Sarı", "Tunç", "Bozkurt", "Karaca"]
CUSTOMER_CITIES = [("Istanbul", 30), ("Ankara", 15), ("Izmir", 12), ("Bursa", 8), ("Antalya", 8),
                   ("Eskişehir", 7), ("Kocaeli", 5), ("Konya", 4), ("Adana", 3), ("Trabzon", 2),
                   ("Gaziantep", 2), ("Kayseri", 2), ("Samsun", 2)]
EMAIL_DOMAINS = ["gmail.com", "hotmail.com", "outlook.com", "yahoo.com", "icloud.com", "yandex.com"]
TR_ASCII = str.maketrans("çğıöşüÇĞİÖŞÜâ", "cgiosuCGIOSUa")


def ascii_slug(s: str) -> str:
    return s.translate(TR_ASCII).lower().replace(" ", "")


def phone() -> str:
    return f"+90 5{R.choice('0345')}{R.randint(0, 9)} {R.randint(100, 999)} {R.randint(10, 99)} {R.randint(10, 99)}"


# ----------------------------------------------------------------------------------------------
# Build the model
# ----------------------------------------------------------------------------------------------
@dataclass
class Hall:
    hall_id: int
    venue_id: int
    name: str
    type: str
    sections: list = field(default_factory=list)     # [(section_id, code, category_id)]
    seats: dict = field(default_factory=dict)        # section_id -> [(seat_id, row, no)]

    def categories(self):
        return sorted({c for _, _, c in self.sections})

    def capacity(self):
        return sum(len(v) for v in self.seats.values())


halls: list[Hall] = []
section_rows, seat_rows = [], []
hid = sid = seat_id = 0
for vid, _, _, _, _, hl in VENUES:
    for hname, htype in hl:
        hid += 1
        layout_key = htype
        if htype == "THEATRE" and vid in (2, 5):
            layout_key = "THEATRE_BIG"
        h = Hall(hid, vid, hname, htype)
        for code, sname, cat, rows, per_row in LAYOUT[layout_key]:
            sid += 1
            h.sections.append((sid, code, cat))
            section_rows.append((sid, hid, code, sname, cat))
            h.seats[sid] = []
            for r in range(rows):
                row = chr(ord("A") + r)
                for n in range(1, per_row + 1):
                    seat_id += 1
                    h.seats[sid].append((seat_id, row, n))
                    seat_rows.append((seat_id, sid, row, n))
        halls.append(h)
hall_by_id = {h.hall_id: h for h in halls}
seat_section = {s[0]: s[1] for s in seat_rows}
section_cat = {s[0]: s[4] for s in section_rows}
section_hall = {s[0]: s[1] for s in section_rows}

# --- events ------------------------------------------------------------------------------------
events = []   # dict(event_id, organizer_id, title, kind, duration, sub)
eid = 0
for title, artist, genre, org in CONCERTS:
    eid += 1
    events.append(dict(event_id=eid, organizer_id=org + 1, title=title, kind="CONCERT",
                       duration=R.choice([105, 120, 135, 150]), sub=(artist, genre)))
for title, pw, director, age, org in PLAYS:
    eid += 1
    events.append(dict(event_id=eid, organizer_id=org + 1, title=title, kind="THEATRE",
                       duration=R.choice([95, 110, 125, 140, 165]), sub=(pw, director, age)))
for title, lang, subt, dur, org in FILMS:
    eid += 1
    events.append(dict(event_id=eid, organizer_id=org + 1, title=title, kind="FILM",
                       duration=dur, sub=(title, lang, subt)))

BASE_PRICE = {"CONCERT": {1: 3500, 2: 2200, 3: 1500, 4: 900},
              "THEATRE": {1: 1500, 2: 950, 3: 700, 4: 450},
              "FILM": {2: 320, 3: 240}}
MONTH_WEIGHT = [8, 8, 10, 10, 9, 7, 6, 6, 9, 10, 10, 12]   # quieter summer, busy December

# performances per event: concerts 2-3 (tour), plays 3-4 (run in one hall), films 3-5 (several halls)
perf_counts = {}
for e in events:
    perf_counts[e["event_id"]] = {"CONCERT": R.choice([2, 2, 3, 3]), "THEATRE": R.choice([3, 3, 4, 4]),
                                  "FILM": R.choice([3, 4, 4, 5])}[e["kind"]]
# adjust to exactly 120 performances
while sum(perf_counts.values()) != 120:
    e = R.choice(events)
    lo, hi = {"CONCERT": (2, 3), "THEATRE": (3, 4), "FILM": (3, 5)}[e["kind"]]
    c = perf_counts[e["event_id"]]
    if sum(perf_counts.values()) > 120 and c > lo:
        perf_counts[e["event_id"]] -= 1
    elif sum(perf_counts.values()) < 120 and c < hi:
        perf_counts[e["event_id"]] += 1

halls_of = {k: [h for h in halls if h.type == k] for k in ("CONCERT", "THEATRE", "FILM")}
busy = set()            # (hall_id, date)
performances = []       # dict
START_HOUR = {"CONCERT": (21, 0), "THEATRE": (20, 30), "FILM": (20, 0)}


def pick_month() -> int:
    return R.choices(range(1, 13), weights=MONTH_WEIGHT)[0]


# guarantee: some events run in December (Q9) and the year-end gala on 30 Dec
order = list(events)
R.shuffle(order)
# every month gets at least two event runs (12 months of activity), the rest follow MONTH_WEIGHT
month_plan = {e["event_id"]: (i % 12) + 1 for i, e in enumerate(order[:24])}
pid = 0
for e in order:
    kind = e["kind"]
    n = perf_counts[e["event_id"]]
    if e["title"] == "Yılbaşı Gala Konseri":
        first_day = date(2026, 12, 27)
    else:
        m = month_plan.get(e["event_id"]) or pick_month()
        first_day = date(2026, m, R.randint(1, 26))
        if first_day < date(2026, 1, 8):
            first_day = date(2026, 1, 8)
    if kind == "THEATRE":
        hall_seq = [R.choice(halls_of["THEATRE"])] * n                      # a run in one hall
        day_gaps = [0] + [R.choice([1, 2, 7]) for _ in range(n - 1)]
    elif kind == "CONCERT":
        hall_seq = R.sample(halls_of["CONCERT"], n)                         # a tour
        day_gaps = [0] + [R.choice([2, 3, 5, 7]) for _ in range(n - 1)]
    else:
        hall_seq = R.sample(halls_of["FILM"], min(n, 4))
        hall_seq += R.sample(halls_of["FILM"], n - len(hall_seq))
        day_gaps = [0] + [R.choice([0, 1, 2]) for _ in range(n - 1)]
    d = first_day
    for i in range(n):
        d = d + timedelta(days=day_gaps[i])
        h = hall_seq[i]
        while (h.hall_id, d) in busy or d.year != 2026:
            d = d + timedelta(days=1)
            if d.year != 2026:
                d = date(2026, 12, 31)
                while (h.hall_id, d) in busy:
                    d -= timedelta(days=1)
        busy.add((h.hall_id, d))
        hh, mm = START_HOUR[kind]
        if kind == "THEATRE" and d.weekday() == 6 and R.random() < 0.5:
            hh, mm = 15, 0                                                    # Sunday matinee
        starts = datetime(d.year, d.month, d.day, hh, mm, tzinfo=TZ)
        pid += 1
        performances.append(dict(performance_id=pid, event=e, hall=h, starts=starts,
                                  ends=starts + timedelta(minutes=e["duration"])))
performances.sort(key=lambda p: p["starts"])
# renumber in time order (nicer ids)
for i, p in enumerate(performances, 1):
    p["performance_id"] = i
perf_by_id = {p["performance_id"]: p for p in performances}

# price lists: premiere +15 %, Friday/Saturday +10 %, rounded to 10 TRY
first_perf = {}
for p in performances:
    first_perf.setdefault(p["event"]["event_id"], p["performance_id"])
for p in performances:
    k = p["event"]["kind"]
    factor = 1.0
    if first_perf[p["event"]["event_id"]] == p["performance_id"]:
        factor = 1.15
    elif p["starts"].weekday() in (4, 5):
        factor = 1.10
    ev_adj = 0.9 + (p["event"]["event_id"] % 5) * 0.05                 # some events dearer
    p["prices"] = {c: money(round(BASE_PRICE[k][c] * factor * ev_adj / 10) * 10)
                   for c in p["hall"].categories()}

# ---------------------------------------------------------------------------------------------
# Staff
# ---------------------------------------------------------------------------------------------
staff = []   # (id, name, email, job, venue, supervisor, login, hired)
used_names = set()


def person():
    while True:
        n = f"{R.choice(FIRST)} {R.choice(LAST)}"
        if n not in used_names:
            used_names.add(n)
            return n


def add_staff(job, venue, sup, login=None):
    sid_ = len(staff) + 1
    name = person()
    email = f"{ascii_slug(name.split()[0])}.{ascii_slug(name.split()[1])}@ladinbilet.com.tr"
    hired = date(R.randint(2016, 2025), R.randint(1, 12), R.randint(1, 28))
    staff.append((sid_, name, email, job, venue, sup, login, hired))
    return sid_


gm = add_staff("GENERAL_MANAGER", None, None)
admin = add_staff("ADMINISTRATOR", None, gm)
fin1 = add_staff("FINANCE_OFFICER", None, gm)
fin2 = add_staff("FINANCE_OFFICER", None, fin1)
mkt1 = add_staff("MARKETING_OFFICER", None, gm)
mkt2 = add_staff("MARKETING_OFFICER", None, mkt1)
pl1 = add_staff("EVENT_PLANNER", None, gm)
pl2 = add_staff("EVENT_PLANNER", None, pl1)
venue_staff = {}
for vid, *_ in VENUES:
    mgr = add_staff("VENUE_MANAGER", vid, gm)
    clerk = add_staff("BOX_OFFICE_CLERK", vid, mgr, "demo_clerk" if vid == 1 else None)
    door = add_staff("DOOR_STAFF", vid, mgr, "demo_door" if vid == 1 else None)
    ushers = [add_staff("USHER", vid, mgr) for _ in range(3)]
    venue_staff[vid] = dict(manager=mgr, clerk=clerk, door=door, ushers=ushers)

# ---------------------------------------------------------------------------------------------
# Customers
# ---------------------------------------------------------------------------------------------
customers = []   # dict(id, name, email, phone, city, created)
emails = set()
for cid in range(1, 301):
    name = f"{R.choice(FIRST)} {R.choice(LAST)}"
    base = ascii_slug(name.split()[0]) + "." + ascii_slug(name.split()[1])
    email = f"{base}@{R.choice(EMAIL_DOMAINS)}"
    k = 2
    while email in emails:
        email = f"{base}{k}@{R.choice(EMAIL_DOMAINS)}"
        k += 1
    emails.add(email)
    city = R.choices([c for c, _ in CUSTOMER_CITIES], weights=[w for _, w in CUSTOMER_CITIES])[0]
    customers.append(dict(id=cid, name=name, email=email, phone=phone() if R.random() < 0.85 else None,
                          city=city, created=None, first_hold=None))
venue_city = {v[0]: v[2] for v in VENUES}
active_customers = customers[:262]          # 38 customers never book (query 3)
local = {}
for c in active_customers:
    local.setdefault(c["city"], []).append(c)

# ---------------------------------------------------------------------------------------------
# Promo codes (validity windows; max_redemptions set after assignment)
# ---------------------------------------------------------------------------------------------
PROMOS = [  # code, pct, from, to
    ("KIS10", "10", "2026-01-01", "2026-02-28"), ("SEVGILI14", "14", "2026-02-01", "2026-02-15"),
    ("BAHAR15", "15", "2026-03-15", "2026-05-15"), ("OGRENCI10", "10", "2026-01-01", "2026-12-31"),
    ("YAZ20", "20", "2026-06-01", "2026-08-31"), ("ERKEN20", "20", "2026-09-01", "2026-10-15"),
    ("TIYATRO15", "15", "2026-10-01", "2026-11-30"), ("EKIM10", "10", "2026-10-01", "2026-10-31"),
    ("KASIM12", "12", "2026-11-01", "2026-11-30"), ("YILBASI25", "25", "2026-12-01", "2026-12-31"),
]
promos = []
for i, (code, pct, f, t) in enumerate(PROMOS, 1):
    vf = datetime.fromisoformat(f).replace(tzinfo=TZ)
    vt = datetime.fromisoformat(t).replace(hour=23, minute=59, second=59, tzinfo=TZ)
    promos.append(dict(id=i, code=code, pct=Decimal(pct), vf=vf, vt=vt, used=0))

# ---------------------------------------------------------------------------------------------
# Bookings: simulate every performance in time order
# ---------------------------------------------------------------------------------------------
@dataclass
class Booking:
    perf: dict
    customer: dict
    channel: str
    held: datetime
    status: str = "HELD"
    confirmed: datetime | None = None
    closed: datetime | None = None
    cancel_from_confirmed: bool = False
    seats: list = field(default_factory=list)          # [(seat_id, category_id)]
    promo: dict | None = None
    booking_id: int = 0


SELLOUT_TARGET = 0.92
past = [p for p in performances if p["starts"] < SNAPSHOT]
future = [p for p in performances if p["starts"] >= SNAPSHOT]
# four past performances in smaller halls become (almost) sold out
small_past = [p for p in past if p["hall"].type in ("FILM", "THEATRE") and p["starts"].month in (3, 5, 10, 11)]
sellouts = {p["performance_id"] for p in R.sample(small_past, 4)}
# a few performances have blocked seats (technical equipment)
blocked_perfs = {p["performance_id"] for p in R.sample(performances, 10)}

bookings: list[Booking] = []
history_events = []   # (time, seq, perf_id, seat_id, action, old, new, booking, changed_by)
seq = 0


def ev(t, p, s, action, old, new, b, by):
    global seq
    seq += 1
    history_events.append((t, seq, p, s, action, old, new, b, by))


def lead_time(p) -> timedelta:
    r = R.random()
    if r < 0.17:
        days = R.uniform(0.1, 3)
    elif r < 0.28:
        days = R.uniform(3, 7)
    elif r < 0.72:
        days = R.uniform(7, 30)
    else:
        days = R.uniform(30, 85)
    return timedelta(days=days)


def choose_customer(p):
    city = venue_city[p["hall"].venue_id]
    if city in local and R.random() < 0.5:
        return R.choice(local[city])
    return R.choice(active_customers)


def seat_free(state, s, t):
    """state: seat_id -> release time (None = forever). Free if not taken or released before t."""
    if s not in state:
        return True
    rel = state[s]
    return rel is not None and rel <= t


for p in performances:
    pid_ = p["performance_id"]
    h = p["hall"]
    ini = init_at(p["starts"])
    state = {}   # seat_id -> release time (None = sold or blocked for good)
    blocked_here = set()
    if pid_ in blocked_perfs:
        sec = next(s for s, code, _ in h.sections if code in ("PAR", "SAL"))
        for seat in h.seats[sec][:R.choice([2, 3, 4])]:
            ev(ini + timedelta(minutes=30), pid_, seat[0], "BLOCK", "AVAILABLE", "BLOCKED", None, "event_planner")
            state[seat[0]] = None
            blocked_here.add(seat[0])
    cap = h.capacity()
    if pid_ in sellouts:
        n_book = 200
    else:
        n_book = R.choices([1, 2, 3, 4, 5, 6], weights=[8, 22, 30, 22, 12, 6])[0]
    latest_hold = min(p["starts"] - timedelta(hours=2), SNAPSHOT - timedelta(minutes=30))
    window_start = ini + timedelta(hours=1)

    def hold_time():
        t = p["starts"] - lead_time(p)
        if t < window_start:                      # sales opened later than the drawn lead time
            span = max((latest_hold - window_start).total_seconds(), 0)
            t = window_start + timedelta(seconds=R.uniform(0, span))
        return t

    holds = sorted(hold_time() for _ in range(n_book))
    holds = [min(t, latest_hold) for t in holds]
    for t in holds:
        t = t.replace(second=R.randint(0, 59), microsecond=0)
        if t.hour < 9:
            t = t.replace(hour=R.randint(9, 12))
        if t > latest_hold or t < ini + timedelta(hours=1):
            continue
        sold = sum(1 for s, rel in state.items() if rel is None and s not in blocked_here)
        if pid_ in sellouts and sold >= SELLOUT_TARGET * cap:
            break
        size = R.choices([1, 2, 3, 4, 5, 6], weights=[10, 34, 20, 24, 7, 5])[0]
        # pick a section (VIP rarer) and contiguous free seats in one row
        secs = list(h.sections)
        weights = [1 if cat == 1 else 3 for _, _, cat in secs]
        chosen = []
        for _attempt in range(6):
            sec_id, _, cat = R.choices(secs, weights=weights)[0]
            free = [s for s in h.seats[sec_id] if seat_free(state, s[0], t)]
            rows = {}
            for s in free:
                rows.setdefault(s[1], []).append(s)
            for row in sorted(rows, key=lambda _: R.random()):
                seats_in_row = sorted(rows[row], key=lambda s: s[2])
                for i in range(len(seats_in_row) - size + 1):
                    block = seats_in_row[i:i + size]
                    if block[-1][2] - block[0][2] == size - 1:
                        chosen = block
                        break
                if chosen:
                    break
            if chosen:
                break
            if len(free) >= size:
                chosen = free[:size]
                break
        if not chosen:
            continue
        cust = choose_customer(p)
        b = Booking(perf=p, customer=cust, channel="BOX_OFFICE" if R.random() < 0.35 else "ONLINE", held=t)
        b.seats = [(s[0], section_cat[seat_section[s[0]]]) for s in chosen]
        # outcome
        r = R.random()
        is_future = p["starts"] >= SNAPSHOT
        expire_p = 0.03 if pid_ in sellouts else 0.08
        cancel_p = 0.02 if pid_ in sellouts else 0.09
        if r < expire_p:
            b.status = "EXPIRED"
            b.closed = t + timedelta(minutes=R.randint(10, 25), seconds=R.randint(0, 59))
        else:
            b.confirmed = t + timedelta(minutes=R.randint(1, 8), seconds=R.randint(0, 59))
            b.status = "CONFIRMED"
            if r < expire_p + cancel_p and not is_future:
                latest_cancel = min(p["starts"] - timedelta(hours=3), SNAPSHOT - timedelta(days=1))
                if latest_cancel > b.confirmed + timedelta(hours=2):
                    span = (latest_cancel - b.confirmed - timedelta(hours=1)).total_seconds()
                    b.closed = b.confirmed + timedelta(hours=1, seconds=R.uniform(0, span))
                    b.closed = b.closed.replace(microsecond=0)
                    b.status = "CANCELLED"
                    b.cancel_from_confirmed = True
        release = b.closed if b.status in ("EXPIRED", "CANCELLED") else None
        for s, _ in b.seats:
            state[s] = release
        bookings.append(b)

# two fresh holds for performances after the snapshot (shown by v_open_bookings)
for p in future[:2]:
    h = p["hall"]
    sec_id = h.sections[-1][0]
    taken = {ss for bb in bookings if bb.perf["performance_id"] == p["performance_id"] for ss, _ in bb.seats}
    blocked = {e[3] for e in history_events if e[2] == p["performance_id"] and e[4] == "BLOCK"}
    free = [s for s in h.seats[sec_id] if s[0] not in taken and s[0] not in blocked][:2]
    b = Booking(perf=p, customer=R.choice(active_customers), channel="ONLINE",
                held=SNAPSHOT - timedelta(minutes=R.randint(2, 6)))
    b.seats = [(s[0], section_cat[seat_section[s[0]]]) for s in free]
    bookings.append(b)

# booking ids in hold order
bookings.sort(key=lambda b: (b.held, b.perf["performance_id"]))
for i, b in enumerate(bookings, 1):
    b.booking_id = i

# customers: created before their first hold
for b in bookings:
    c = b.customer
    if c["first_hold"] is None or b.held < c["first_hold"]:
        c["first_hold"] = b.held
for c in customers:
    if c["first_hold"] is not None:
        c["created"] = c["first_hold"] - timedelta(days=R.randint(1, 400), minutes=R.randint(0, 1440))
    else:
        c["created"] = datetime(2026, R.randint(1, 11), R.randint(1, 28), R.randint(9, 22),
                                R.randint(0, 59), tzinfo=TZ)
    c["created"] = c["created"].replace(microsecond=0)

# promo redemptions: applied at hold time, inside the validity period
for b in bookings:
    if b.status == "HELD":
        continue
    valid = [pr for pr in promos if pr["vf"] <= b.held <= pr["vt"]]
    if valid and R.random() < 0.24:
        pr = R.choice(valid)
        b.promo = pr
        pr["used"] += 1
# max redemptions: three codes almost / fully used (query 12), the others with room left
near_full = {pr["code"] for pr in sorted(promos, key=lambda x: -x["used"])[:3]}
fully_used = sorted(near_full)[0]
for pr in promos:
    if pr["code"] in near_full:
        pr["max"] = pr["used"] if pr["code"] == fully_used else math.ceil(pr["used"] / 0.88)
    else:
        pr["max"] = max(10, int(pr["used"] * 1.6) + 5)

# ---------------------------------------------------------------------------------------------
# Lines, amounts, history, payments, refunds, check-ins
# ---------------------------------------------------------------------------------------------
line_rows, redemption_rows, payment_rows, refund_rows, checkin_rows = [], [], [], [], []
booking_rows = []
pay_id = ref_id = 0
past_cancelled_paid = []
for b in bookings:
    p = b.perf
    pid_ = p["performance_id"]
    by = "box_office" if b.channel == "BOX_OFFICE" else "web_shop"
    clerk = venue_staff[p["hall"].venue_id]["clerk"] if b.channel == "BOX_OFFICE" else None
    prices = [p["prices"][cat] for _, cat in b.seats]
    for i, ((s, cat), price) in enumerate(zip(b.seats, prices), 1):
        line_rows.append((b.booking_id, i, s, price))
    subtotal = sum(prices, Decimal("0"))
    discount = money(subtotal * b.promo["pct"] / 100) if b.promo else Decimal("0.00")
    fee = money(10 * len(b.seats))
    vat = money((subtotal - discount + fee) * Decimal("0.20"))
    total = subtotal - discount + fee + vat
    b.total = total
    if b.promo:
        redemption_rows.append((b.booking_id, b.promo["id"], b.held))
    # seat history
    for s, _ in b.seats:
        ev(b.held, pid_, s, "HOLD", "AVAILABLE", "HELD", b.booking_id, by)
        if b.confirmed:
            ev(b.confirmed, pid_, s, "SALE", "HELD", "SOLD", b.booking_id, by)
        if b.status == "EXPIRED":
            ev(b.closed, pid_, s, "RELEASE", "HELD", "AVAILABLE", b.booking_id, "cleanup_job")
        if b.status == "CANCELLED":
            ev(b.closed, pid_, s, "RELEASE", "SOLD" if b.confirmed else "HELD", "AVAILABLE",
               b.booking_id, by)
    # payments (at confirmation; some split, a few box-office bookings only partly paid)
    if b.confirmed:
        t0 = b.confirmed - timedelta(seconds=R.randint(5, 40))
        method = "CARD" if b.channel == "ONLINE" else R.choice(["CARD", "CARD", "CASH"])
        partly = (b.channel == "BOX_OFFICE" and p["starts"] >= SNAPSHOT and b.status == "CONFIRMED"
                  and R.random() < 0.35)
        if partly:
            parts = [money(total * Decimal("0.5"))]
        elif R.random() < 0.18:
            first = money(total * Decimal(R.choice(["0.3", "0.4", "0.5"])))
            parts = [first, total - first]
        else:
            parts = [total]
        for k, amt in enumerate(parts):
            pay_id += 1
            m = method if k == 0 else "GIFT_VOUCHER"
            payment_rows.append((pay_id, b.booking_id, m, amt, t0 + timedelta(seconds=k * 20), clerk))
        b.paid = sum(parts, Decimal("0"))
        if b.status == "CANCELLED":
            past_cancelled_paid.append(b)
    booking_rows.append((b.booking_id, b.customer["id"], pid_, b.channel, clerk, b.status, b.held,
                         b.confirmed, b.closed, subtotal, discount, fee, vat, total))

# refunds: full or minus a 10 % fee; about a third in two parts (>= 30 rows in total)
for i, b in enumerate(past_cancelled_paid):
    amount = b.paid if i % 3 else money(b.paid * Decimal("0.90"))
    t = b.closed + timedelta(hours=R.randint(2, 70))
    t = min(t, SNAPSHOT - timedelta(minutes=10)).replace(microsecond=0)
    reason = R.choice(["Customer request", "Customer illness", "Travel cancelled",
                       "Duplicate purchase", "Schedule conflict"])
    fin = R.choice([fin1, fin2])
    if i % 3 == 0 or i % 4 == 1:
        first = money(amount * Decimal("0.5"))
        for amt, dt in ((first, t), (amount - first, min(t + timedelta(days=2), SNAPSHOT - timedelta(minutes=5)))):
            ref_id += 1
            refund_rows.append((ref_id, b.booking_id, amt, dt, reason, fin))
    else:
        ref_id += 1
        refund_rows.append((ref_id, b.booking_id, amount, t, reason, fin))

# check-ins for past performances; first check-in makes the booking CHECKED_IN
booking_status_update = {}
for b in bookings:
    p = b.perf
    if b.status != "CONFIRMED" or p["starts"] >= SNAPSHOT:
        continue
    if R.random() > 0.93:
        continue                                            # no-show: stays CONFIRMED
    door = venue_staff[p["hall"].venue_id]["door"]
    gate = R.choice(["A", "A", "B", "C"])
    arrived = False
    late = R.random() < 0.08
    base = p["starts"] - timedelta(minutes=R.randint(5, 80))
    if late:
        base = p["starts"] + timedelta(minutes=R.randint(2, min(45, p["event"]["duration"] - 10)))
    for i, (s, _) in enumerate(b.seats, 1):
        if R.random() < 0.94 or (i == len(b.seats) and not arrived):
            t = (base + timedelta(seconds=R.randint(0, 90) + i * 7)).replace(microsecond=0)
            checkin_rows.append((b.booking_id, i, gate, t, door))
            arrived = True
    if arrived:
        booking_status_update[b.booking_id] = "CHECKED_IN"
booking_rows = [r[:5] + (booking_status_update.get(r[0], r[5]),) + r[6:] for r in booking_rows]

# usher assignments: sections with sold seats, venue's 3 ushers, some sections uncovered
usher_rows = []
sold_sections = {}
for b in bookings:
    if b.status in ("CONFIRMED", "HELD"):
        for s, _ in b.seats:
            sold_sections.setdefault(b.perf["performance_id"], set()).add(seat_section[s])
for p in performances:
    secs = sorted(sold_sections.get(p["performance_id"], set()))
    if not secs:
        continue
    ushers = list(venue_staff[p["hall"].venue_id]["ushers"])
    R.shuffle(ushers)
    if R.random() < 0.25:
        ushers = ushers[:-1]                                # one usher off sick: short of ushers
    for sec, u in zip(secs, ushers):
        usher_rows.append((p["performance_id"], sec, u))

# ---------------------------------------------------------------------------------------------
# Sanity checks of the generated data (the SQL checks in tools/check_seed.sql repeat them)
# ---------------------------------------------------------------------------------------------
n_lines = len(line_rows)
assert len(bookings) >= 400 and n_lines >= 1200, (len(bookings), n_lines)
assert len(payment_rows) >= 350 and len(refund_rows) >= 30, (len(payment_rows), len(refund_rows))
assert len(redemption_rows) >= 80, len(redemption_rows)
assert len(checkin_rows) >= 600 and len(usher_rows) >= 150, (len(checkin_rows), len(usher_rows))
assert len(seat_rows) >= 2500
assert all(pr["used"] <= pr["max"] for pr in promos)

# ---------------------------------------------------------------------------------------------
# Write SQL
# ---------------------------------------------------------------------------------------------
out = []
w = out.append


def insert(table, cols, rows, chunk=400):
    for i in range(0, len(rows), chunk):
        part = rows[i:i + chunk]
        w(f"INSERT INTO {table} ({', '.join(cols)}) VALUES")
        w(",\n".join("  (" + ", ".join(q(v) for v in r) + ")" for r in part) + ";")


w("-- 06_seed.sql — sample data for Ladin Tickets, 1 January - 31 December 2026.")
w("-- GENERATED by tools/gen_seed.py (deterministic). Do not edit by hand: change the generator.")
w("-- Data snapshot: " + ts(SNAPSHOT) + " (all bookings, payments, refunds and check-ins are before it).")
w(f"-- Volumes: {len(VENUES)} venues, {len(halls)} halls, {len(seat_rows)} seats, {len(events)} events, "
  f"{len(performances)} performances, {len(customers)} customers, {len(staff)} staff,")
w(f"--          {len(bookings)} bookings, {n_lines} booking lines, {len(payment_rows)} payments, "
  f"{len(refund_rows)} refunds, {len(promos)} promo codes, {len(redemption_rows)} redemptions,")
w(f"--          {len(checkin_rows)} check-ins, {len(usher_rows)} usher assignments.")
w("SET search_path = ticket;")
w("SET TIME ZONE 'Europe/Istanbul';")
w("SET client_min_messages = warning;")
w("BEGIN;")
w("")
insert("ticket_category", ["category_id", "code", "name", "rank"], CATEGORIES)
insert("venue", ["venue_id", "name", "city", "address", "is_partner"], [v[:5] for v in VENUES])
insert("hall", ["hall_id", "venue_id", "name"], [(h.hall_id, h.venue_id, h.name) for h in halls])
insert("section", ["section_id", "hall_id", "code", "name", "category_id"], section_rows)
insert("seat", ["seat_id", "section_id", "row_label", "seat_no"], seat_rows, chunk=1000)
insert("organizer", ["organizer_id", "name", "kind", "email", "phone", "city", "commission_rate",
                     "contract_fee", "contract_start", "contract_end"],
       [(i, n, k, f"iletisim@{ascii_slug(n.split()[0])}{ascii_slug(n.split()[1])}.com.tr", phone(), c,
         Decimal(cr), money(fee), date(2026, 1, 1), date(2026, 12, 31))
        for i, (n, k, c, cr, fee) in enumerate(ORGANIZERS, 1)])
insert("event", ["event_id", "organizer_id", "title", "kind", "duration_min"],
       [(e["event_id"], e["organizer_id"], e["title"], e["kind"], e["duration"]) for e in events])
insert("concert", ["event_id", "artist", "genre"],
       [(e["event_id"],) + e["sub"] for e in events if e["kind"] == "CONCERT"])
insert("theatre_play", ["event_id", "playwright", "director", "age_limit"],
       [(e["event_id"],) + e["sub"] for e in events if e["kind"] == "THEATRE"])
insert("film_screening", ["event_id", "film_title", "language", "is_subtitled"],
       [(e["event_id"],) + e["sub"] for e in events if e["kind"] == "FILM"])
insert("performance", ["performance_id", "event_id", "hall_id", "starts_at", "ends_at"],
       [(p["performance_id"], p["event"]["event_id"], p["hall"].hall_id, p["starts"], p["ends"])
        for p in performances])
insert("price_list", ["performance_id", "category_id", "price"],
       [(p["performance_id"], c, pr) for p in performances for c, pr in sorted(p["prices"].items())])
insert("customer", ["customer_id", "full_name", "email", "phone", "city", "created_at"],
       [(c["id"], c["name"], c["email"], c["phone"], c["city"], c["created"]) for c in customers])
insert("staff", ["staff_id", "full_name", "email", "job", "venue_id", "supervisor_id", "login_name",
                 "hired_at"], staff)
insert("promo_code", ["promo_code_id", "code", "discount_pct", "valid_from", "valid_to", "max_redemptions"],
       [(pr["id"], pr["code"], pr["pct"], pr["vf"], pr["vt"], pr["max"]) for pr in promos])
insert("booking", ["booking_id", "customer_id", "performance_id", "channel", "clerk_id", "status",
                   "held_at", "confirmed_at", "closed_at", "subtotal", "discount", "service_fee", "vat",
                   "total"], booking_rows)
insert("booking_line", ["booking_id", "line_no", "seat_id", "unit_price"], line_rows, chunk=800)
insert("promo_redemption", ["booking_id", "promo_code_id", "redeemed_at"], redemption_rows)

w("""
-- Seat map of every performance: one AVAILABLE row per seat of its hall, created 90 days before
-- the performance (not before 1 Jan 2026), plus its INIT history row (BR6).
INSERT INTO seat_status (performance_id, seat_id, status, updated_at)
SELECT p.performance_id, s.seat_id, 'AVAILABLE',
       greatest(timestamptz '2026-01-01 09:00:00+03', p.starts_at - interval '90 days')
FROM performance p
JOIN section sc ON sc.hall_id = p.hall_id
JOIN seat s     ON s.section_id = sc.section_id
ORDER BY p.performance_id, s.seat_id;

INSERT INTO seat_status_history (performance_id, seat_id, action, old_status, new_status, changed_at, changed_by)
SELECT performance_id, seat_id, 'INIT', NULL, 'AVAILABLE', updated_at, 'event_planner'
FROM seat_status
ORDER BY updated_at, performance_id, seat_id;
""")
history_events.sort(key=lambda e: (e[0], e[1]))
insert("seat_status_history", ["performance_id", "seat_id", "action", "old_status", "new_status",
                               "booking_id", "changed_at", "changed_by"],
       [(e[2], e[3], e[4], e[5], e[6], e[7], e[0].replace(microsecond=0), e[8]) for e in history_events],
       chunk=800)
insert("payment", ["payment_id", "booking_id", "method", "amount", "paid_at", "received_by"], payment_rows)
insert("refund", ["refund_id", "booking_id", "amount", "refunded_at", "reason", "processed_by"], refund_rows)
insert("check_in", ["booking_id", "line_no", "gate", "checked_in_at", "staff_id"], checkin_rows, chunk=800)
insert("usher_assignment", ["performance_id", "section_id", "staff_id"], usher_rows)

w("""
-- Current seat status = result of the latest history row of each seat (BR6).
-- (When trigger 1 exists, it has already done this and the UPDATE changes nothing.)
UPDATE seat_status ss
SET status     = h.new_status,
    booking_id = CASE WHEN h.new_status IN ('HELD', 'SOLD') THEN h.booking_id END,
    updated_at = h.changed_at
FROM (SELECT DISTINCT ON (performance_id, seat_id)
             performance_id, seat_id, new_status, booking_id, changed_at
      FROM seat_status_history
      ORDER BY performance_id, seat_id, changed_at DESC, history_id DESC) h
WHERE ss.performance_id = h.performance_id
  AND ss.seat_id = h.seat_id
  AND (ss.status, ss.booking_id, ss.updated_at) IS DISTINCT FROM (h.new_status,
       CASE WHEN h.new_status IN ('HELD', 'SOLD') THEN h.booking_id END, h.changed_at);

-- seats_remaining = number of AVAILABLE seats (BR1, BR6)
UPDATE performance p
SET seats_remaining = c.available
FROM (SELECT performance_id, count(*) FILTER (WHERE status = 'AVAILABLE') AS available
      FROM seat_status GROUP BY performance_id) c
WHERE c.performance_id = p.performance_id
  AND p.seats_remaining IS DISTINCT FROM c.available;

""")
w("-- identity columns continue after the explicit ids")
w("DO $$\nBEGIN")
for table, col in [("ticket_category", "category_id"), ("venue", "venue_id"), ("hall", "hall_id"),
                   ("section", "section_id"), ("seat", "seat_id"), ("organizer", "organizer_id"),
                   ("event", "event_id"), ("performance", "performance_id"), ("customer", "customer_id"),
                   ("staff", "staff_id"), ("promo_code", "promo_code_id"), ("booking", "booking_id"),
                   ("payment", "payment_id"), ("refund", "refund_id")]:
    w(f"    PERFORM setval(pg_get_serial_sequence('ticket.{table}', '{col}'), (SELECT max({col}) FROM {table}));")
w("END $$;")
w("")
w("COMMIT;")
w("ANALYZE;")

OUT.write_text("\n".join(out) + "\n", encoding="utf-8")
print(f"wrote {OUT} ({OUT.stat().st_size // 1024} KB): {len(bookings)} bookings, {n_lines} lines, "
      f"{len(payment_rows)} payments, {len(refund_rows)} refunds, {len(redemption_rows)} redemptions, "
      f"{len(checkin_rows)} check-ins, {len(usher_rows)} usher assignments, "
      f"{len(history_events)} history rows (+ INIT)")
