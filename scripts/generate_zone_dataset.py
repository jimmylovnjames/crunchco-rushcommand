#!/usr/bin/env python3
"""
Generates the custom CrunchCo Warehouse Microclimate & Zone Extension Dataset
(Build Your Own Dataset Technology Bonus).

Extends the official CrunchCo dataset with 3 new relational tables:
  1. warehouseZones.csv   - 4 physical microclimate zones inside LOC-WARE-001
  2. humidityReadings.csv - 72 hours of Harrisburg PA winter-storm zone humidity readings
  3. lotZoneMap.csv       - maps every SC_Data.ProductInventory lot to a physical zone, rack, and moisture sensitivity
"""
import csv
import math
import os
import sys
from datetime import datetime, timedelta

ZONES = [
    {
        "ZoneId": "ZONE-A",
        "LocationId": "LOC-WARE-001",
        "Name": "Dry Confectionery & Candy Bay",
        "ProductCategories": "Candy",
        "MaxHumidityPct": 55.0,
        "WarningHumidityPct": 48.0,
        "TargetTempC": 18.0,
        "DraftFactor": 0.72,
        "Notes": "Candy canes and peppermint bark get sticky above 55% RH.",
    },
    {
        "ZoneId": "ZONE-B",
        "LocationId": "LOC-WARE-001",
        "Name": "Climate-Controlled Chocolate Vault",
        "ProductCategories": "Chocolate,Beverage",
        "MaxHumidityPct": 58.0,
        "WarningHumidityPct": 52.0,
        "TargetTempC": 15.5,
        "DraftFactor": 0.58,
        "Notes": "Prevents sugar bloom on truffles and dark chocolate Santas.",
    },
    {
        "ZoneId": "ZONE-C",
        "LocationId": "LOC-WARE-001",
        "Name": "North Dock Draft Bay",
        "ProductCategories": "Cookies,Gift Basket",
        "MaxHumidityPct": 56.0,
        "WarningHumidityPct": 50.0,
        "TargetTempC": 16.5,
        "DraftFactor": 0.86,
        "Notes": "Adjacent to loading dock doors; damp winter air infiltrates rapidly during storms.",
    },
    {
        "ZoneId": "ZONE-D",
        "LocationId": "LOC-WARE-001",
        "Name": "Nuts, Snacks & Packaging Aisle",
        "ProductCategories": "Nuts,Snacks,Packaging",
        "MaxHumidityPct": 65.0,
        "WarningHumidityPct": 58.0,
        "TargetTempC": 19.0,
        "DraftFactor": 0.68,
        "Notes": "Sealed tins and packaging; higher moisture tolerance than soft baked goods.",
    },
]

CATEGORY_TO_ZONE = {
    "Candy": ("ZONE-A", "High"),
    "Chocolate": ("ZONE-B", "Medium"),
    "Beverage": ("ZONE-B", "Medium"),
    "Cookies": ("ZONE-C", "High"),
    "Gift Basket": ("ZONE-C", "High"),
    "Nuts": ("ZONE-D", "Low"),
    "Snacks": ("ZONE-D", "Medium"),
    "Packaging": ("ZONE-D", "Low"),
}


def dew_point(temp_c: float, rh_pct: float) -> float:
    rh = max(1.0, min(100.0, rh_pct))
    a, b = 17.625, 243.04
    gamma = math.log(rh / 100.0) + (a * temp_c) / (b + temp_c)
    return round((b * gamma) / (a - gamma), 2)


def generate(dataset_dir: str, out_dir: str):
    os.makedirs(out_dir, exist_ok=True)

    # 1. warehouseZones.csv
    zones_path = os.path.join(out_dir, "warehouseZones.csv")
    with open(zones_path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(ZONES[0].keys()))
        w.writeheader()
        w.writerows(ZONES)

    # 2. humidityReadings.csv (72 hours: Dec 9 08:00 through Dec 12 07:00, 2026)
    readings_path = os.path.join(out_dir, "humidityReadings.csv")
    start = datetime(2026, 12, 9, 8, 0, 0)
    readings = []
    idx = 1
    for h in range(72):
        ts = (start + timedelta(hours=h)).strftime("%Y-%m-%d %H:%M:%S")
        # Winter storm rolls in on Dec 11 morning (around hour 48..71)
        storm = math.exp(-((h - 58) ** 2) / 110.0)
        outdoor_rh = round(min(95.0, 52.0 + 36.0 * storm + 3.0 * math.sin(h / 4.0)), 1)
        outdoor_temp = round(1.5 + 2.5 * storm - 1.8 * math.cos(h / 6.0), 1)
        for z in ZONES:
            # Indoor zone RH responds to outdoor RH weighted by DraftFactor
            baseline = 36.0 if z["ZoneId"] == "ZONE-B" else 40.0
            zone_rh = round(min(92.0, baseline + (outdoor_rh - baseline) * z["DraftFactor"]), 1)
            zone_temp = round(z["TargetTempC"] - (1.4 * z["DraftFactor"] * storm), 1)
            dp = dew_point(zone_temp, zone_rh)
            alert = 1 if zone_rh >= z["MaxHumidityPct"] else 0
            readings.append({
                "ReadingId": f"HUM-{idx:04d}",
                "LocationId": z["LocationId"],
                "ZoneId": z["ZoneId"],
                "RecordedAt": ts,
                "OutdoorHumidityPct": outdoor_rh,
                "ZoneHumidityPct": zone_rh,
                "TempC": zone_temp,
                "DewPointC": dp,
                "Source": "harrisburg-weather-sensor",
                "AlertTriggered": alert,
            })
            idx += 1

    with open(readings_path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(readings[0].keys()))
        w.writeheader()
        w.writerows(readings)

    # 3. lotZoneMap.csv (links real CrunchCo productInventory lots to zones)
    products_csv = os.path.join(dataset_dir, "products.csv")
    inv_csv = os.path.join(dataset_dir, "productInventory.csv")
    lot_map_path = os.path.join(out_dir, "lotZoneMap.csv")

    prod_cat = {}
    if os.path.exists(products_csv):
        with open(products_csv, newline="", encoding="utf-8") as f:
            for r in csv.DictReader(f):
                prod_cat[r["ID"]] = r.get("Category", "Snacks")

    lot_rows = []
    if os.path.exists(inv_csv):
        with open(inv_csv, newline="", encoding="utf-8") as f:
            for i, r in enumerate(csv.DictReader(f), start=1):
                pid = r["ProductId"]
                cat = prod_cat.get(pid, "Snacks")
                zone_id, sens = CATEGORY_TO_ZONE.get(cat, ("ZONE-D", "Low"))
                rack = f"R{(i % 8) + 1:02d}-B{((i // 8) % 4) + 1}"
                lot_rows.append({
                    "LotId": r["id"],
                    "ProductId": pid,
                    "ZoneId": zone_id,
                    "RackBin": rack,
                    "MoistureSensitivity": sens,
                })

    with open(lot_map_path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=["LotId", "ProductId", "ZoneId", "RackBin", "MoistureSensitivity"])
        w.writeheader()
        w.writerows(lot_rows)

    print(
        f"Generated custom dataset in {out_dir}: "
        f"{len(ZONES)} zones, {len(readings)} humidity readings, {len(lot_rows)} lot-zone mappings."
    )


if __name__ == "__main__":
    ds = sys.argv[1] if len(sys.argv) > 1 else "dataset"
    out = sys.argv[2] if len(sys.argv) > 2 else "custom-dataset"
    generate(ds, out)
