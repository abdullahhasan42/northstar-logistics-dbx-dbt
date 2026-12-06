"""Northstar source extract generator.

Simulates one year of a regional carrier's operations and writes the extracts
the way four source systems would hand them over: a TMS, a legacy Oracle
export, a driver mobile app and partner EDI. Every run with the same arguments
produces byte-identical files, because time comes from a fixed reference clock
and every random draw comes from one seeded generator.

Output layout (relative to --out):
    raw/<entity>.csv                     initial history, extracted at the reference clock
    batches/batch_NNN/<entity>.csv       one folder per following day

Each daily batch carries the shipments created the day before, every open
shipment whose status moved since the last extract, tracking events received
in that window (including late ELD syncs), the day's fuel transactions,
and a share of late corrections to older shipments (same shipment_id,
newer ingested_at).

The dirt is deliberate and documented in docs/decisions.md.

Usage:
    python data/generator/generate.py --out data --batches 7 --seed 42
"""
from __future__ import annotations

import argparse
import csv
import json
import math
import random
from dataclasses import dataclass, field
from datetime import date, datetime, time, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

UTC = timezone.utc

# --------------------------------------------------------------------------
# Reference data. City and state always travel together; the timezone is the
# real IANA zone for that city, so offsets follow daylight saving.
# --------------------------------------------------------------------------
CITIES = [
    # city, state, lat, lon, tz
    ("Seattle", "WA", 47.6062, -122.3321, "America/Los_Angeles"),
    ("Tacoma", "WA", 47.2529, -122.4443, "America/Los_Angeles"),
    ("Spokane", "WA", 47.6588, -117.4260, "America/Los_Angeles"),
    ("Yakima", "WA", 46.6021, -120.5059, "America/Los_Angeles"),
    ("Portland", "OR", 45.5152, -122.6784, "America/Los_Angeles"),
    ("Eugene", "OR", 44.0521, -123.0868, "America/Los_Angeles"),
    ("Medford", "OR", 42.3265, -122.8756, "America/Los_Angeles"),
    ("Boise", "ID", 43.6150, -116.2023, "America/Boise"),
    ("Idaho Falls", "ID", 43.4917, -112.0339, "America/Boise"),
    ("Missoula", "MT", 46.8721, -113.9940, "America/Denver"),
    ("Billings", "MT", 45.7833, -108.5007, "America/Denver"),
    ("Great Falls", "MT", 47.5053, -111.3008, "America/Denver"),
    ("Salt Lake City", "UT", 40.7608, -111.8910, "America/Denver"),
    ("Denver", "CO", 39.7392, -104.9903, "America/Denver"),
    ("Fort Collins", "CO", 40.5853, -105.0844, "America/Denver"),
]
CITY = {c[0]: c for c in CITIES}
STATE_TZ = {"WA": "America/Los_Angeles", "OR": "America/Los_Angeles", "ID": "America/Boise",
            "MT": "America/Denver", "UT": "America/Denver", "CO": "America/Denver"}
MOUNTAIN_STATES = {"ID", "MT", "UT", "CO"}

CARRIERS = {"NSL": 0.75, "RLX": 1.0, "TMT": 1.25, "HBR": 1.05, "PCK": 1.45}  # code -> lateness multiplier
SOURCES = [("TMS_Core", 0.58), ("Legacy_Oracle", 0.17), ("Mobile_App", 0.15), ("Partner_EDI", 0.10)]
EXCEPTION_REASONS = ["WeatherDelay", "VehicleBreakdown", "CustomerNotAvailable", "AddressIssue",
                     "Overweight", "Damaged", "Misroute"]
FIRST = ["Maria", "James", "Ana", "Tyler", "Priya", "Marcus", "Hannah", "Diego", "Grace", "Owen",
         "Leah", "Samuel", "Rosa", "Caleb", "Nora", "Isaac", "Elena", "Wyatt", "Megan", "Andre",
         "Joy", "Luis", "Kara", "Ben", "Tessa", "Ray", "Dana", "Victor", "Iris", "Cole"]
LAST = ["Alvarez", "Brooks", "Chen", "Dalton", "Espinoza", "Fischer", "Garner", "Holt", "Ingram",
        "Jensen", "Kowalski", "Lindqvist", "Morales", "Nakamura", "Ortega", "Pruitt", "Quinn",
        "Ramsey", "Sorensen", "Tran", "Underwood", "Vance", "Whitaker", "Yazzie", "Zimmerman"]
NAME_A = ["Cascade", "Columbia", "Summit", "Ridgeline", "Snake River", "Wasatch", "Bitterroot",
          "Front Range", "Palouse", "Willamette", "Big Sky", "Tamarack"]
NAME_B = ["Supply", "Distributors", "Building Products", "Foods", "Ag Partners", "Industrial",
          "Paper Co", "Outdoor", "Beverage", "Hardware"]

N_CUSTOMERS, N_DRIVERS, N_VEHICLES = 140, 95, 68
SHIPMENTS_PER_WEEKDAY = 58  # weekends run at roughly a third


def haversine_miles(a, b) -> float:
    lat1, lon1, lat2, lon2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    h = math.sin((lat2 - lat1) / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin((lon2 - lon1) / 2) ** 2
    return 3958.8 * 2 * math.asin(math.sqrt(h))


@dataclass
class Shipment:
    sid: str
    customer_id: str
    origin: dict
    dest: dict
    driver_id: str | None
    vehicle_id: str | None
    carrier: str
    source: str
    created: date
    pickup: date
    planned_delivery: date
    outcome: str  # Delivered | Exception | Returned
    actual_delivery: date | None
    weight: int
    miles: int
    revenue: float | None
    cost: float
    pod_missing: bool  # Delivered but the proof-of-delivery date never made it into the extract
    events: list = field(default_factory=list)

    def status_on(self, d: date) -> str:
        if d < self.pickup:
            return "Created"
        end = self.actual_delivery or self.planned_delivery
        if self.outcome == "Delivered":
            if d >= end:
                return "Delivered"
            return "PickedUp" if d == self.pickup else "InTransit"
        # Exception and Returned resolve on the planned delivery day
        if d >= self.planned_delivery:
            return self.outcome
        return "PickedUp" if d == self.pickup else "InTransit"

    def last_change(self, d: date) -> date:
        """Date of the most recent status change on or before d."""
        st = self.status_on(d)
        if st == "Created":
            return self.created
        if st == "PickedUp":
            return self.pickup
        if st == "InTransit":
            return self.pickup + timedelta(days=1)
        return self.actual_delivery or self.planned_delivery


class World:
    def __init__(self, seed: int, start: date, end: date, batches: int, late_rate: float):
        self.r = random.Random(seed)
        self.start, self.end, self.n_batches, self.late_rate = start, end, batches, late_rate
        self.clock = datetime.combine(end + timedelta(days=1), time(6, 0), UTC)  # history extract time
        self.horizon = end + timedelta(days=batches + 1)  # first day nothing is simulated for

    # ---------------------------------------------------------------- dimensions
    def build_dimensions(self):
        r = self.r
        self.facilities = []
        hubs = [("Seattle", "Hub"), ("Portland", "Hub"), ("Boise", "Hub"), ("Salt Lake City", "Hub"),
                ("Denver", "Hub"), ("Spokane", "Terminal"), ("Billings", "Terminal"), ("Missoula", "Terminal"),
                ("Tacoma", "CrossDock"), ("Eugene", "Terminal"), ("Yakima", "Terminal"), ("Medford", "Terminal"),
                ("Idaho Falls", "Terminal"), ("Great Falls", "Terminal"), ("Fort Collins", "Terminal"),
                ("Seattle", "CustomerSite"), ("Portland", "CrossDock"), ("Denver", "CrossDock"),
                ("Salt Lake City", "CustomerSite"), ("Boise", "CustomerSite"), ("Spokane", "CustomerSite"),
                ("Billings", "CustomerSite")]
        for i, (city, ftype) in enumerate(hubs, start=1):
            c = CITY[city]
            self.facilities.append({
                "facility_id": f"FAC{i:03d}", "facility_name": f"{city} {ftype}", "facility_type": ftype,
                "city": city, "state": c[1], "lat": round(c[2] + r.uniform(-0.04, 0.04), 5),
                "lon": round(c[3] + r.uniform(-0.04, 0.04), 5), "timezone": c[4]})
        self.new_facility = {"facility_id": "FAC023", "facility_name": "Bozeman Terminal", "facility_type": "Terminal",
                             "city": "Bozeman", "state": "MT", "lat": 45.6770, "lon": -111.0429,
                             "timezone": "America/Denver"}

        self.customers = []
        for i in range(1, N_CUSTOMERS + 1):
            c = r.choice(CITIES)
            cid = f"CUST-{i:04d}" if i % 7 else f"C{i:05d}"  # accounts migrated from the legacy CRM keep the old key
            self.customers.append({
                "customer_id": cid, "customer_name": f"{r.choice(NAME_A)} {r.choice(NAME_B)}",
                "city": c[0], "state": c[1], "region": "Mountain" if c[1] in MOUNTAIN_STATES - {"ID"} else "Northwest",
                "tier": r.choices("ABC", weights=[0.15, 0.45, 0.40])[0],
                "credit_limit_usd": r.choice(["25000", "50000", "100000", "250000", ""]),
                "active_flag": r.choices(["true", "false"], weights=[0.93, 0.07])[0],
                "created_at": (date(2021, 3, 1) + timedelta(days=r.randint(0, 1200))).isoformat(),
                "updated_at": datetime.combine(date(2025, 6, 1) + timedelta(days=r.randint(0, 150)),
                                               time(r.randint(8, 17), r.randint(0, 59)), UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "_num": i})
        self.driver_rel = {}
        self.drivers = []
        terminals = [f for f in self.facilities if f["facility_type"] in ("Hub", "Terminal")]
        for i in range(1, N_DRIVERS + 1):
            did = f"DRV{i:04d}"
            self.driver_rel[did] = math.exp(r.gauss(0, 0.35))
            self.drivers.append({
                "driver_id": did, "driver_name": f"{r.choice(FIRST)} {r.choice(LAST)}",
                "license_class": r.choices(["CDL-A", "CDL-B"], weights=[0.8, 0.2])[0],
                "home_terminal": r.choice(terminals)["city"],
                "hire_date": (date(2014, 1, 1) + timedelta(days=r.randint(0, 4000))).isoformat(),
                "status": r.choices(["Active", "OnLeave", "Terminated"], weights=[0.86, 0.08, 0.06])[0],
                "safety_score": f"{max(2.5, min(5.0, 4.6 - (self.driver_rel[did] - 1) * 1.5 + r.gauss(0, 0.25))):.1f}"})
        self.vehicles = []
        self.vehicle_mpg = {}
        for i in range(1, N_VEHICLES + 1):
            vid = f"VEH-{i:03d}"
            vtype = r.choices(["Tractor", "Reefer", "Flatbed", "StraightTruck"], weights=[0.5, 0.2, 0.15, 0.15])[0]
            self.vehicle_mpg[vid] = {"StraightTruck": 8.5, "Reefer": 5.9}.get(vtype, 6.6) + r.uniform(-0.4, 0.4)
            self.vehicles.append({
                "vehicle_id": vid, "vin": f"1XKYD49X{r.randint(10, 99)}J{r.randint(100000, 999999)}",
                "vehicle_type": vtype, "capacity_lbs": str(26000 if vtype == "StraightTruck" else r.choice([44000, 45000, 48000])),
                "year": str(r.randint(2016, 2025)),
                "status": r.choices(["InService", "Available", "Maintenance", "Retired"], weights=[0.62, 0.25, 0.09, 0.04])[0],
                "last_maintenance_date": (self.end - timedelta(days=r.randint(5, 200))).isoformat()})

    # ---------------------------------------------------------------- shipments
    def build_shipments(self):
        r = self.r
        self.shipments: list[Shipment] = []
        n = 0
        d = self.start
        active_drivers = [x["driver_id"] for x in self.drivers if x["status"] != "Terminated"]
        vids = [v["vehicle_id"] for v in self.vehicles if v["status"] != "Retired"]
        while d <= self.horizon - timedelta(days=1):
            volume = SHIPMENTS_PER_WEEKDAY if d.weekday() < 5 else SHIPMENTS_PER_WEEKDAY // 3
            volume = max(1, int(volume * r.uniform(0.85, 1.15)))
            for _ in range(volume):
                n += 1
                o = r.choice(self.facilities)
                de = r.choice([f for f in self.facilities if f["facility_id"] != o["facility_id"]])
                miles = max(25, round(haversine_miles((o["lat"], o["lon"]), (de["lat"], de["lon"])) * 1.18))
                pickup = d + timedelta(days=r.choices([0, 1, 2], weights=[0.5, 0.4, 0.1])[0])
                transit = 1 + miles // 450 + r.choice([0, 1])
                planned = pickup + timedelta(days=transit)
                carrier = r.choices(list(CARRIERS), weights=[0.4, 0.18, 0.16, 0.14, 0.12])[0]
                driver = r.choice(active_drivers) if r.random() > 0.035 else None
                outcome = r.choices(["Delivered", "Exception", "Returned"], weights=[0.955, 0.03, 0.015])[0]
                actual = None
                if outcome == "Delivered":
                    p_late = 0.12 * CARRIERS[carrier] * (self.driver_rel.get(driver, 1.0))
                    if planned.month in (12, 1, 2) and (o["state"] in MOUNTAIN_STATES or de["state"] in MOUNTAIN_STATES):
                        p_late += 0.07  # passes over the Rockies and the Blues in winter
                    if r.random() < min(p_late, 0.6):
                        delay = r.choices([1, 2, 3, 4, 5], weights=[0.58, 0.24, 0.1, 0.05, 0.03])[0]
                    else:
                        delay = -1 if r.random() < 0.14 else 0
                    actual = planned + timedelta(days=delay)
                weight = r.randint(600, 44000)
                rate = r.uniform(2.3, 3.4)
                revenue = round(miles * rate + weight * 0.012 + 95, 2)
                cost = round(revenue * r.uniform(0.68, 0.94), 2)
                self.shipments.append(Shipment(
                    sid=f"SHP{n:07d}", customer_id=r.choice(self.customers)["customer_id"], origin=o, dest=de,
                    driver_id=driver, vehicle_id=r.choice(vids) if r.random() > 0.025 else None, carrier=carrier,
                    source=r.choices([s for s, _ in SOURCES], weights=[w for _, w in SOURCES])[0],
                    created=d, pickup=pickup, planned_delivery=planned, outcome=outcome, actual_delivery=actual,
                    weight=weight, miles=miles, revenue=revenue if r.random() > 0.02 else None, cost=cost,
                    pod_missing=outcome == "Delivered" and r.random() < 0.03))
            d += timedelta(days=1)

    def shipment_row(self, s: Shipment, as_of: date, ingested_at: datetime, pod_filled: bool = False) -> dict:
        """One TMS row as a given source system would format it."""
        r = self.r
        status = s.status_on(as_of)
        actual = s.actual_delivery if status == "Delivered" else None
        if actual and s.pod_missing and not pod_filled:
            actual = None
        cust = s.customer_id
        created = s.created.isoformat()
        weight = str(s.weight)
        if s.source == "Legacy_Oracle":
            created = f"{s.created.month}/{s.created.day}/{s.created.year}"
            if cust.startswith("CUST-"):
                cust = f"C{int(cust[5:]):05d}"
        elif s.source == "Partner_EDI":
            weight = f"{s.weight} lbs"
        return {
            "shipment_id": s.sid, "customer_id": cust, "origin_facility_id": s.origin["facility_id"],
            "dest_facility_id": s.dest["facility_id"], "driver_id": s.driver_id or "", "vehicle_id": s.vehicle_id or "",
            "carrier_code": s.carrier if r.random() > 0.03 else s.carrier.lower() + " ",
            "created_date": created, "planned_pickup_date": s.pickup.isoformat(),
            "planned_delivery_date": s.planned_delivery.isoformat(),
            "actual_delivery_date": actual.isoformat() if actual else "",
            "status": status, "weight_lbs": weight, "planned_miles": str(s.miles),
            "revenue_usd": "" if s.revenue is None else f"{s.revenue:.2f}", "cost_usd": f"{s.cost:.2f}",
            "source_system": s.source, "ingested_at": ingested_at.strftime("%Y-%m-%dT%H:%M:%SZ")}

    # ---------------------------------------------------------------- events
    def build_events(self):
        r = self.r
        self.events = []
        eid = 0
        for s in self.shipments:
            o, de = CITY[s.origin["city"]], CITY[s.dest["city"]]
            mid = min(CITIES, key=lambda c: abs(c[2] - (o[2] + de[2]) / 2) + abs(c[3] - (o[3] + de[3]) / 2))
            plan = [("Created", s.created, o, 9), ("PickedUp", s.pickup, o, 7)]
            end = s.actual_delivery or s.planned_delivery
            span = max(1, (end - s.pickup).days)
            for k in range(r.choice([1, 1, 2])):
                plan.append(("InTransit", s.pickup + timedelta(days=min(span - 1, k) if span > 1 else 0), mid, 13 + 3 * k))
            if s.outcome == "Delivered":
                plan += [("OutForDelivery", end, de, 6), ("Delivered", end, de, 11)]
            else:
                plan.append(("Exception", s.planned_delivery, mid, 15))
            if s.outcome == "Delivered" and s.actual_delivery and s.actual_delivery > s.planned_delivery:
                plan.insert(-2, ("Exception", s.planned_delivery, mid, 10))
            for status, day, city, hour in plan:
                eid += 1
                local = datetime.combine(day, time(min(hour + r.randint(0, 3), 23), r.randint(0, 59), r.randint(0, 59)),
                                         ZoneInfo(city[4]))
                lag = timedelta(minutes=r.randint(1, 50))
                if r.random() < 0.03:
                    lag = timedelta(days=r.randint(1, 5), hours=r.randint(0, 12))  # ELD unit offline, syncs later
                self.events.append({"eid": f"EVT{eid:08d}", "s": s, "status": status, "local": local, "city": city,
                                    "received": local.astimezone(UTC) + lag,
                                    "source": r.choices(["ELD", "Mobile", "PartnerAPI", "Manual"], weights=[0.5, 0.3, 0.15, 0.05])[0],
                                    "reason": r.choice(EXCEPTION_REASONS) if status == "Exception" else None})

    def event_row(self, e: dict, with_app_version: bool) -> dict:
        r = self.r
        local: datetime = e["local"]
        if e["source"] == "ELD":
            ts = local.isoformat(timespec="seconds")  # local wall clock with its real offset
        elif e["source"] == "PartnerAPI":
            ts = local.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
        else:
            ts = local.strftime("%Y-%m-%d %H:%M:%S")  # naive local time; the zone has to come from the location
        city = e["city"]
        lat, lon = round(city[2] + r.uniform(-0.08, 0.08), 5), round(city[3] + r.uniform(-0.08, 0.08), 5)
        row = {"raw_payload": "", "received_at": e["received"].strftime("%Y-%m-%dT%H:%M:%SZ"), "is_nested": "false",
               "event_id": e["eid"], "shipment_id": e["s"].sid, "event_ts": ts, "event_status": e["status"],
               "location_city": city[0], "location_state": city[1], "exception_reason": e["reason"] or "",
               "latitude": str(lat), "longitude": str(lon), "source": e["source"]}
        if e["source"] == "PartnerAPI" and r.random() < 0.55:
            payload = {"event": {"id": e["eid"], "status": e["status"], "ts": ts},
                       "shipment": {"id": e["s"].sid},
                       "location": {"city": city[0], "state": city[1], "geo": {"lat": lat, "lon": lon}},
                       "exception": {"reason": e["reason"]} if e["reason"] else None,
                       "source": "PartnerAPI"}
            row = {k: "" for k in row} | {"raw_payload": json.dumps(payload, separators=(",", ":")),
                                          "received_at": row["received_at"], "is_nested": "true"}
        if with_app_version:
            row["app_version"] = "4.2.0" if e["source"] == "Mobile" else ""
        return row

    def malformed_events(self, n: int, received: datetime, start_id: int) -> list[dict]:
        rows = []
        for k in range(n):
            rows.append({"raw_payload": "", "received_at": received.strftime("%Y-%m-%dT%H:%M:%SZ"), "is_nested": "false",
                         "event_id": f"EVTX{start_id + k:07d}", "shipment_id": "", "event_ts": "not-a-timestamp",
                         "event_status": "???", "location_city": "", "location_state": "", "exception_reason": "parse_error",
                         "latitude": "", "longitude": "", "source": "Unknown"})
        return rows

    # ---------------------------------------------------------------- fuel
    def build_fuel(self):
        """Fuel follows the miles: each vehicle buys roughly miles / mpg gallons per month, in fill-ups."""
        r = self.r
        miles = {}
        for s in self.shipments:
            if s.vehicle_id:
                key = (s.vehicle_id, s.pickup.year, s.pickup.month)
                miles[key] = miles.get(key, 0) + s.miles * 1.08  # deadhead
        self.fuel = []
        n = 0
        for (vid, y, m), mi in sorted(miles.items()):
            gallons_left = mi / self.vehicle_mpg[vid]
            first = date(y, m, 1)
            last = min((date(y + (m == 12), m % 12 + 1, 1) - timedelta(days=1)), self.horizon - timedelta(days=1))
            if first < self.start:
                first = self.start
            while gallons_left > 20:
                g = round(min(gallons_left, r.uniform(70, 150)), 1)
                gallons_left -= g
                n += 1
                st = r.choice(list(STATE_TZ))
                price = round(r.uniform(3.55, 4.45) + (0.45 if st in ("WA", "OR") else 0) + (0.2 if m in (6, 7, 8) else 0), 3)
                self.fuel.append({"n": n, "vid": vid, "day": first + timedelta(days=r.randint(0, max(0, (last - first).days))),
                                  "gallons": g, "price": price, "vendor": r.choice(["Pilot", "Loves", "TA", "Maverik", "Sinclair", "CFN"]),
                                  "state": st})
        self.fuel.sort(key=lambda f: (f["day"], f["n"]))

    def fuel_row(self, f: dict) -> dict:
        r = self.r
        vid = f["vid"] if r.random() > 0.025 else f["vid"].replace("-", "")  # fuel card vendor drops the dash
        txn = f["day"].isoformat() if r.random() > 0.08 else f["day"].strftime("%Y%m%d")
        total = "" if r.random() < 0.03 else f"{f['gallons'] * f['price']:.2f}"
        return {"txn_id": f"FUEL{f['n']:06d}", "vehicle_id": vid, "txn_date": txn, "gallons": f"{f['gallons']:.1f}",
                "price_per_gallon": f"{f['price']:.3f}", "total_cost": total, "vendor": f["vendor"], "state": f["state"]}

    # ---------------------------------------------------------------- extracts
    def history(self) -> dict[str, list[dict]]:
        r = self.r
        asof = self.end
        ships = []
        for s in self.shipments:
            if s.created > self.end:
                continue
            changed = s.last_change(asof)
            ts = datetime.combine(changed, time(6, 0), UTC) + timedelta(minutes=r.randint(0, 240))
            ships.append(self.shipment_row(s, asof, min(ts, self.clock)))
        # Dirt: a few rows the TMS should never have emitted
        for row in r.sample(ships, 9):
            row["weight_lbs"] = r.choice(["0", "99999", "n/a"])
        for row in r.sample(ships, 4):
            row["status"] = "Unknwn"
        for row in r.sample(ships, int(len(ships) * 0.015)):
            row["customer_id"] = ""
        ships += [dict(x) for x in r.sample(ships, int(len(ships) * 0.009))]  # double-sent rows from the EDI gateway
        r.shuffle(ships)
        events = [self.event_row(e, False) for e in self.events if e["received"] <= self.clock]
        events += self.malformed_events(12, self.clock - timedelta(hours=3), 1)
        fuel = [self.fuel_row(f) for f in self.fuel if f["day"] <= self.end]
        customers = [{k: v for k, v in c.items() if k != "_num"} for c in self.customers]
        return {"shipments": ships, "tracking_events": events, "fuel_transactions": fuel, "customers": customers,
                "drivers": self.drivers, "vehicles": self.vehicles, "facilities": self.facilities}

    def batch(self, k: int) -> dict[str, list[dict]]:
        r = self.r
        # The history is extracted on the morning after `end`; batch k is extracted k days
        # later, so batch 1 covers exactly the 24 hours after the history cut-off.
        day = self.end + timedelta(days=k + 1)       # extract taken on the morning of `day`
        prev, now = day - timedelta(days=1), datetime.combine(day, time(6, 0), UTC)
        last_clock = now - timedelta(days=1)
        ships = []
        for s in self.shipments:
            if s.created > prev:
                continue
            if s.created == prev or s.status_on(prev) != s.status_on(prev - timedelta(days=1)):
                ships.append(self.shipment_row(s, prev, now - timedelta(minutes=r.randint(5, 300))))
        new_or_moved = {x["shipment_id"] for x in ships}
        # Late corrections: proof-of-delivery dates that finally arrive, and rebills on older loads
        pool = [s for s in self.shipments if s.outcome == "Delivered" and s.sid not in new_or_moved
                and timedelta(days=3) <= (prev - (s.actual_delivery or s.planned_delivery)) <= timedelta(days=60)]
        n_corr = int(round(len(ships) * self.late_rate))
        for s in r.sample(pool, min(n_corr, len(pool))):
            row = self.shipment_row(s, prev, now - timedelta(minutes=r.randint(5, 300)), pod_filled=True)
            if s.revenue is not None and r.random() < 0.5:
                row["revenue_usd"] = f"{s.revenue * r.uniform(1.02, 1.12):.2f}"  # accessorial charges added on rebill
            ships.append(row)
        events = [self.event_row(e, k >= 2) for e in self.events if last_clock < e["received"] <= now]
        if k % 3 == 0:
            events += self.malformed_events(2, now - timedelta(hours=2), 100 + k * 10)
        fuel = [self.fuel_row(f) for f in self.fuel if f["day"] == prev]
        if k >= 3:
            # From the third drop the partner EDI gateway starts emitting a couple of rows
            # with the key blanked out. Placed after every other draw for the batch, so
            # history and batches 1 and 2 stay byte-identical to earlier runs.
            for row in r.sample(ships, 2):
                ships.append(dict(row, shipment_id=""))
        out = {"shipments": ships, "tracking_events": events, "fuel_transactions": fuel}
        if k in (2, 5):  # account managers re-tier a few customers
            changed = []
            for c in r.sample(self.customers, 3):
                c["tier"] = {"A": "B", "B": r.choice("AC"), "C": "B"}[c["tier"]]
                c["credit_limit_usd"] = r.choice(["50000", "100000", "250000"])
                c["updated_at"] = (now - timedelta(hours=r.randint(7, 20))).strftime("%Y-%m-%dT%H:%M:%SZ")
                changed.append({kk: v for kk, v in c.items() if kk != "_num"})
            out["customers"] = changed
        if k == 3:
            out["facilities"] = [self.new_facility]
        return out


def write_csv(path: Path, rows: list[dict]):
    path.parent.mkdir(parents=True, exist_ok=True)
    cols: list[str] = []
    for row in rows:
        for c in row:
            if c not in cols:
                cols.append(c)
    with path.open("w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=cols, quoting=csv.QUOTE_MINIMAL, lineterminator="\n")
        w.writeheader()
        for row in rows:
            w.writerow({c: row.get(c, "") for c in cols})


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--out", default=str(Path(__file__).resolve().parents[1]), help="data folder (default: repo data/)")
    ap.add_argument("--start", default="2025-11-24", help="first shipment creation date (history)")
    ap.add_argument("--end", default="2026-11-22", help="last day covered by the history extract")
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--batches", type=int, default=7, help="daily batch folders after the history")
    ap.add_argument("--late-rate", type=float, default=0.15,
                    help="late corrections per batch, as a share of that batch's shipment rows")
    a = ap.parse_args()

    w = World(a.seed, date.fromisoformat(a.start), date.fromisoformat(a.end), a.batches, a.late_rate)
    w.build_dimensions()
    w.build_shipments()
    w.build_events()
    w.build_fuel()
    out = Path(a.out)
    hist = w.history()
    for name, rows in hist.items():
        write_csv(out / "raw" / f"{name}.csv", rows)
    print(f"history extract at {w.clock.isoformat()}")
    for name, rows in hist.items():
        print(f"  raw/{name}.csv{'':<22}{len(rows):>8,}")
    seen = {"tracking_events": set(), "fuel_transactions": set()}

    def no_overlap(extract: dict, label: str):
        """Events and fuel purchases are immutable: each must appear in exactly one extract."""
        for feed, key in (("tracking_events", "event_id"), ("fuel_transactions", "txn_id")):
            ids = [r.get(key) or r.get("raw_payload", "")[:40] for r in extract.get(feed, [])]
            clash = seen[feed].intersection(ids)
            if clash:
                raise SystemExit(f"{label}: {len(clash)} {feed} rows already sent in an earlier extract")
            seen[feed].update(ids)

    no_overlap(hist, "history")
    for k in range(1, a.batches + 1):
        b = w.batch(k)
        no_overlap(b, f"batch_{k:03d}")
        for name, rows in b.items():
            write_csv(out / "batches" / f"batch_{k:03d}" / f"{name}.csv", rows)
        print(f"  batch_{k:03d}: " + ", ".join(f"{n}={len(v)}" for n, v in b.items()))

    delivered = [s for s in w.shipments if s.outcome == "Delivered" and s.created <= w.end and s.actual_delivery
                 and s.actual_delivery <= w.end]
    otr = sum(s.actual_delivery <= s.planned_delivery for s in delivered) / max(1, len(delivered))
    print(f"true on-time rate in history: {otr:.3f} over {len(delivered):,} delivered shipments")


if __name__ == "__main__":
    main()
