#!/usr/bin/env python3
"""
Local Verification Preview Server for CrunchCo RushCommand.
Implements the exact same /api/rushcommand REST contract and Embedded Python analytics logic
directly against the CrunchCo CSVs and custom-dataset/ so all API endpoints, business rules,
and the web dashboard can be verified locally even without Docker.
"""
import argparse
import csv
import json
import math
import os
import urllib.parse
import urllib.request
from collections import defaultdict
from datetime import datetime, timedelta
from http.server import BaseHTTPRequestHandler, HTTPServer

SNAP_STR = os.environ.get("RUSHCOMMAND_SNAPSHOT_DATE", "2026-12-11")
SNAP_DATE = datetime.strptime(SNAP_STR, "%Y-%m-%d")


def parse_dt(val):
    if not val:
        return None
    s = str(val).strip()[:19]
    for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%dT%H:%M:%S", "%Y-%m-%d"):
        try:
            return datetime.strptime(s, fmt)
        except Exception:
            pass
    return None


def dew_point(tc, rh):
    rh = max(1.0, min(100.0, rh))
    a, b = 17.625, 243.04
    g = math.log(rh / 100.0) + (a * tc) / (b + tc)
    return round((b * g) / (a - g), 2)


class LocalStore:
    def __init__(self, data_dir: str, custom_dir: str, root_dir: str, weather_url: str):
        self.data_dir = data_dir
        self.custom_dir = custom_dir
        self.root_dir = root_dir
        self.weather_url = weather_url
        self.alerts = {}
        self.reload()

    def _csv(self, folder, name):
        path = os.path.join(folder, name)
        if not os.path.exists(path):
            return []
        with open(path, newline="", encoding="utf-8") as f:
            return list(csv.DictReader(f))

    def reload(self):
        self.suppliers = self._csv(self.data_dir, "suppliers.csv")
        self.products = self._csv(self.data_dir, "products.csv")
        self.customers = self._csv(self.data_dir, "customers.csv")
        self.inventory = self._csv(self.data_dir, "productInventory.csv")
        self.pos = self._csv(self.data_dir, "purchaseOrders.csv")
        self.supply_shipments = self._csv(self.data_dir, "supplyShipments.csv")
        self.sales_orders = self._csv(self.data_dir, "salesOrders.csv")
        self.sales_order_lines = self._csv(self.data_dir, "salesOrderLines.csv")
        self.zones = self._csv(self.custom_dir, "warehouseZones.csv")
        self.readings = self._csv(self.custom_dir, "humidityReadings.csv")
        self.lot_zones = self._csv(self.custom_dir, "lotZoneMap.csv")
        self._seed_initial_alerts()

    def _seed_initial_alerts(self):
        latest = {}
        for r in self.readings:
            latest[r["ZoneId"]] = r
        for z in self.zones:
            zid = z["ZoneId"]
            lat = latest.get(zid)
            if not lat:
                continue
            rh = float(lat["ZoneHumidityPct"])
            mx = float(z["MaxHumidityPct"])
            warn = float(z["WarningHumidityPct"])
            if rh >= warn:
                uid = f"HUM-ALERT-{zid}-{lat['RecordedAt'][:10]}"
                if uid not in self.alerts:
                    self.alerts[uid] = {
                        "uid": uid,
                        "description": (
                            f"High humidity in {zid} ({z['Name']}): {rh}% RH "
                            f"(threshold {mx}% RH, outdoor {lat['OutdoorHumidityPct']}% RH, dew point {lat['DewPointC']}C). "
                            f"Protect {z['ProductCategories']} stock."
                        ),
                        "status": "open",
                        "severity": 1 if rh >= mx else 2,
                        "impactedObjectType": "Location",
                        "impactedObjectId": z["LocationId"],
                        "triggerType": "KPI",
                    }

    def supplier_kpi(self):
        sup_meta = {s["ID"]: s for s in self.suppliers}
        po_stats = defaultdict(lambda: {"poCount": 0, "poValue": 0.0, "openPOs": 0})
        for r in self.pos:
            sid = r["SupplierId"]
            po_stats[sid]["poCount"] += 1
            po_stats[sid]["poValue"] += float(r.get("OrderValue") or 0)
            if (r.get("Status") or "").lower() == "open":
                po_stats[sid]["openPOs"] += 1

        stats = defaultdict(lambda: {"delivered": 0, "onTime": 0, "late": 0, "inTransit": 0, "lateDays": []})
        for r in self.supply_shipments:
            sid = r["SupplierId"]
            dd = parse_dt(r.get("DeliveryDate"))
            com = parse_dt(r.get("CommittedDeliveryDate"))
            req = parse_dt(r.get("RequestedDeliveryDate"))
            target = com or req
            if dd:
                stats[sid]["delivered"] += 1
                if target and dd <= target:
                    stats[sid]["onTime"] += 1
                elif target:
                    stats[sid]["late"] += 1
                    stats[sid]["lateDays"].append(round((dd - target).total_seconds() / 86400.0, 2))
                else:
                    stats[sid]["onTime"] += 1
            else:
                stats[sid]["inTransit"] += 1

        out = []
        tot_d = tot_ot = 0
        for sid in sorted(sup_meta.keys()):
            st = stats[sid]
            meta = sup_meta[sid]
            po = po_stats[sid]
            d, ot, lt = st["delivered"], st["onTime"], st["late"]
            tot_d += d
            tot_ot += ot
            pct = round(100.0 * ot / d, 1) if d else 0.0
            avg_l = round(sum(st["lateDays"]) / len(st["lateDays"]), 1) if st["lateDays"] else 0.0
            if pct < 58.0:
                risk, act = "HIGH", "Escalate today: add 3-day safety buffer and verify in-transit ETAs"
            elif pct < 65.0:
                risk, act = "MEDIUM", "Monitor open POs and confirm dock appointments 48h ahead"
            else:
                risk, act = "LOW", "Preferred backup supplier for urgent holiday replenishment"
            out.append({
                "supplierId": sid,
                "supplierName": meta["Name"],
                "supplierType": meta["Type"],
                "delivered": d,
                "onTime": ot,
                "late": lt,
                "onTimePct": pct,
                "avgLateDays": avg_l,
                "inTransit": st["inTransit"],
                "poCount": po["poCount"],
                "openPOs": po["openPOs"],
                "poValueUsd": round(po["poValue"], 2),
                "riskTier": risk,
                "recommendedAction": act,
            })
        out.sort(key=lambda x: x["onTimePct"])
        return {
            "snapshotDate": SNAP_STR,
            "overallOnTimePct": round(100.0 * tot_ot / tot_d, 1) if tot_d else 0.0,
            "totalDelivered": tot_d,
            "totalOnTime": tot_ot,
            "totalLate": tot_d - tot_ot,
            "suppliers": out,
        }

    def next_expiring_lot(self, item_id: str, min_shelf_days: int = 21):
        cutoff = SNAP_DATE + timedelta(days=min_shelf_days)
        prod_map = {p["ID"]: p for p in self.products}
        p = prod_map.get(item_id, {"Name": item_id, "Category": "Unknown"})
        zmap = {z["LotId"]: z for z in self.lot_zones if z["ProductId"] == item_id}
        eligible, skipped = [], []
        for r in self.inventory:
            if r["ProductId"] != item_id:
                continue
            lot_id = r["id"]
            qty = float(r["Quantity"] or 0)
            exp_dt = parse_dt(r.get("ExpirationDate"))
            days_left = (exp_dt - SNAP_DATE).days if exp_dt else None
            z = zmap.get(lot_id, {})
            entry = {
                "lotId": lot_id,
                "productId": item_id,
                "productName": p["Name"],
                "locationId": r["LocationId"],
                "quantity": qty,
                "uom": r.get("UoM") or "Each",
                "expirationDate": exp_dt.strftime("%Y-%m-%d %H:%M:%S") if exp_dt else None,
                "daysUntilExpiry": days_left,
                "zoneId": z.get("ZoneId", "UNASSIGNED"),
                "rackBin": z.get("RackBin", "N/A"),
                "moistureSensitivity": z.get("MoistureSensitivity", "Medium"),
            }
            if qty <= 0:
                entry["skipReason"] = "OUT_OF_STOCK"
                skipped.append(entry)
            elif exp_dt is None:
                eligible.append(entry)
            elif exp_dt < SNAP_DATE:
                entry["skipReason"] = "EXPIRED"
                skipped.append(entry)
            elif exp_dt < cutoff:
                entry["skipReason"] = "EXPIRING_WITHIN_MIN_SHELF_LIFE"
                skipped.append(entry)
            else:
                eligible.append(entry)
        eligible.sort(key=lambda x: (x["expirationDate"] or "9999-12-31", x["lotId"]))
        skipped.sort(key=lambda x: (x["expirationDate"] or "9999-12-31", x["lotId"]))
        return {
            "snapshotDate": SNAP_STR,
            "minShelfDays": min_shelf_days,
            "shippableCutoffDate": cutoff.strftime("%Y-%m-%d"),
            "productId": item_id,
            "productName": p["Name"],
            "category": p["Category"],
            "nextLot": eligible[0] if eligible else None,
            "eligibleLotCount": len(eligible),
            "eligibleLots": eligible,
            "skippedLotCount": len(skipped),
            "skippedLots": skipped,
        }

    def expiry_summary(self):
        c3 = SNAP_DATE + timedelta(days=21)
        c60 = SNAP_DATE + timedelta(days=60)
        prods = {p["ID"]: p["Name"] for p in self.products}
        buckets = {
            "expired": {"lots": 0, "units": 0.0},
            "expiringWithin3Weeks": {"lots": 0, "units": 0.0},
            "shippable3wTo60d": {"lots": 0, "units": 0.0},
            "safe60dPlus": {"lots": 0, "units": 0.0},
        }
        tot = 0.0
        by_p = {}
        for r in self.inventory:
            pid = r["ProductId"]
            q = float(r["Quantity"] or 0)
            exp = parse_dt(r.get("ExpirationDate"))
            tot += q
            if exp and exp < SNAP_DATE:
                b = "expired"
            elif exp and exp < c3:
                b = "expiringWithin3Weeks"
            elif exp and exp < c60:
                b = "shippable3wTo60d"
            else:
                b = "safe60dPlus"
            buckets[b]["lots"] += 1
            buckets[b]["units"] += q
            p = by_p.setdefault(pid, {
                "productId": pid, "productName": prods.get(pid, pid),
                "totalUnits": 0.0, "unshippableUnits": 0.0, "shippableUnits": 0.0, "lotCount": 0,
            })
            p["totalUnits"] += q
            p["lotCount"] += 1
            if b in ("expired", "expiringWithin3Weeks"):
                p["unshippableUnits"] += q
            else:
                p["shippableUnits"] += q
        unship = buckets["expired"]["units"] + buckets["expiringWithin3Weeks"]["units"]
        return {
            "snapshotDate": SNAP_STR,
            "shippableCutoffDate": c3.strftime("%Y-%m-%d"),
            "totalLots": len(self.inventory),
            "totalUnits": round(tot, 1),
            "unshippableUnits": round(unship, 1),
            "expiringInventoryPct": round(100.0 * unship / tot, 1) if tot else 0.0,
            "buckets": buckets,
            "byProduct": sorted(by_p.values(), key=lambda x: -x["unshippableUnits"]),
        }

    def humidity_status(self):
        lot_cnt = defaultdict(int)
        for z in self.lot_zones:
            lot_cnt[z["ZoneId"]] += 1
        latest = {}
        hist = defaultdict(list)
        for r in self.readings:
            zid = r["ZoneId"]
            latest[zid] = r
            hist[zid].append({
                "recordedAt": r["RecordedAt"],
                "zoneHumidityPct": float(r["ZoneHumidityPct"]),
                "outdoorHumidityPct": float(r["OutdoorHumidityPct"]),
                "tempC": float(r["TempC"]),
                "dewPointC": float(r["DewPointC"]),
            })
        out = []
        breaches = 0
        for z in self.zones:
            zid = z["ZoneId"]
            lat = latest.get(zid)
            cur = float(lat["ZoneHumidityPct"]) if lat else 42.0
            mx = float(z["MaxHumidityPct"])
            wn = float(z["WarningHumidityPct"])
            status = "CRITICAL" if cur >= mx else ("WARNING" if cur >= wn else "NORMAL")
            if status != "NORMAL":
                breaches += 1
            out.append({
                "zoneId": zid,
                "locationId": z["LocationId"],
                "name": z["Name"],
                "productCategories": z["ProductCategories"],
                "maxHumidityPct": mx,
                "warningHumidityPct": wn,
                "currentHumidityPct": cur,
                "outdoorHumidityPct": float(lat["OutdoorHumidityPct"]) if lat else 50.0,
                "tempC": float(lat["TempC"]) if lat else float(z["TargetTempC"]),
                "dewPointC": float(lat["DewPointC"]) if lat else 8.0,
                "draftFactor": float(z["DraftFactor"]),
                "status": status,
                "atRiskLots": lot_cnt[zid] if status != "NORMAL" else 0,
                "totalLots": lot_cnt[zid],
                "lastRecordedAt": lat["RecordedAt"] if lat else None,
                "notes": z["Notes"],
                "trend24h": hist[zid][-24:],
            })
        return {
            "locationId": "LOC-WARE-001",
            "locationName": "CrunchCo Distribution Center, Harrisburg, PA",
            "zonesInAlert": breaches,
            "zones": out,
        }

    def ingest_humidity(self, mode: str = "storm"):
        outdoor_rh = 88.0 if mode != "dry" else 42.0
        source = f"local-{mode}-weather"
        if self.weather_url:
            try:
                u = f"{self.weather_url}?mode={mode}" if mode else self.weather_url
                with urllib.request.urlopen(u, timeout=3) as resp:
                    w = json.loads(resp.read().decode("utf-8"))
                peak = w.get("peak_24h") or w.get("current") or {}
                outdoor_rh = float(peak.get("relative_humidity_2m", outdoor_rh))
                source = w.get("source", source)
            except Exception:
                pass
        recorded_at = "2026-12-11 22:00:00"
        ingested, issues = [], []
        for z in self.zones:
            zid = z["ZoneId"]
            draft = float(z["DraftFactor"])
            base = 36.0 if zid == "ZONE-B" else 40.0
            z_rh = round(min(94.0, base + (outdoor_rh - base) * draft), 1)
            z_temp = round(float(z["TargetTempC"]) - (1.4 * draft if outdoor_rh > 70 else 0.0), 1)
            dp = dew_point(z_temp, z_rh)
            mx, wn = float(z["MaxHumidityPct"]), float(z["WarningHumidityPct"])
            alert = 1 if z_rh >= wn else 0
            rec = {
                "ReadingId": f"LIVE-{zid}-{len(self.readings)+1}",
                "LocationId": z["LocationId"],
                "ZoneId": zid,
                "RecordedAt": recorded_at,
                "OutdoorHumidityPct": str(outdoor_rh),
                "ZoneHumidityPct": str(z_rh),
                "TempC": str(z_temp),
                "DewPointC": str(dp),
                "Source": source,
                "AlertTriggered": str(alert),
            }
            self.readings.append(rec)
            ingested.append({
                "readingId": rec["ReadingId"], "zoneId": zid, "zoneName": z["Name"],
                "outdoorHumidityPct": outdoor_rh, "zoneHumidityPct": z_rh,
                "maxHumidityPct": mx, "dewPointC": dp, "alertTriggered": bool(alert),
            })
            if alert:
                uid = f"HUM-ALERT-{zid}-{recorded_at[:10]}"
                iss = {
                    "uid": uid,
                    "description": (
                        f"High humidity in {zid} ({z['Name']}): {z_rh}% RH "
                        f"(threshold {mx}% RH, outdoor {outdoor_rh}% RH, dew point {dp}C). "
                        f"Protect {z['ProductCategories']} stock."
                    ),
                    "status": "open",
                    "severity": 1 if z_rh >= mx else 2,
                    "impactedObjectType": "Location",
                    "impactedObjectId": z["LocationId"],
                    "triggerType": "KPI",
                }
                self.alerts[uid] = iss
                issues.append({"uid": uid, "mode": "created", "issue": iss})
        return {
            "status": "ingested", "source": source, "recordedAt": recorded_at,
            "outdoorHumidityPct": outdoor_rh, "zonesEvaluated": len(ingested),
            "readings": ingested, "issuesCreatedOrUpdated": issues,
        }

    def late_sales_orders(self, limit: int = 50):
        custs = {c["ID"]: c["Name"] for c in self.customers}
        late = []
        open_late = 0
        tot_val = 0.0
        for r in self.sales_orders:
            st = r["Status"]
            req = parse_dt(r.get("RequestedDeliveryDate"))
            com = parse_dt(r.get("CommittedDeliveryDate"))
            val = float(r.get("OrderValue") or 0)
            is_late, dl = False, 0
            if st == "Open" and req and req < SNAP_DATE:
                is_late, dl = True, (SNAP_DATE - req).days
            elif com and req and com > req:
                is_late, dl = True, (com - req).days
            if is_late:
                if st == "Open":
                    open_late += 1
                tot_val += val
                cid = r["CustomerId"]
                late.append({
                    "orderId": r["ID"], "customerId": cid, "customerName": custs.get(cid, cid),
                    "status": st, "orderValueUsd": round(val, 2),
                    "requestedDeliveryDate": req.strftime("%Y-%m-%d") if req else None,
                    "committedDeliveryDate": com.strftime("%Y-%m-%d") if com else None,
                    "daysLate": dl,
                })
        late.sort(key=lambda x: (-1 if x["status"] == "Open" else 0, -x["daysLate"], -x["orderValueUsd"]))
        return {
            "snapshotDate": SNAP_STR, "totalSalesOrders": len(self.sales_orders),
            "lateSalesOrders": len(late), "openLateSalesOrders": open_late,
            "lateOrderValueUsd": round(tot_val, 2), "orders": late[:limit],
        }

    def revenue_by_product(self):
        prods = {p["ID"]: p for p in self.products}
        agg = defaultdict(lambda: {"revenueUsd": 0.0, "units": 0.0, "lineCount": 0})
        tot = 0.0
        for r in self.sales_order_lines:
            pid = r["ProductId"]
            v = float(r.get("Value") or 0)
            q = float(r.get("Quantity") or 0)
            agg[pid]["revenueUsd"] += v
            agg[pid]["units"] += q
            agg[pid]["lineCount"] += 1
            tot += v
        items = []
        for pid, st in agg.items():
            p = prods.get(pid, {})
            items.append({
                "productId": pid, "productName": p.get("Name", pid),
                "category": p.get("Category", "Gift Basket"),
                "revenueUsd": round(st["revenueUsd"], 2),
                "unitsOrdered": int(st["units"]),
                "lineCount": st["lineCount"],
                "sharePct": round(100.0 * st["revenueUsd"] / tot, 1) if tot else 0.0,
            })
        items.sort(key=lambda x: -x["revenueUsd"])
        return {"totalRevenueUsd": round(tot, 2), "products": items}

    def overview(self):
        sup = self.supplier_kpi()
        exp = self.expiry_summary()
        hum = self.humidity_status()
        so = self.late_sales_orders(10)
        rev = self.revenue_by_product()
        open_alerts = [a for a in self.alerts.values() if a["status"] != "closed"]
        worst = sup["suppliers"][0] if sup["suppliers"] else None
        priorities = []
        if open_alerts:
            priorities.append({
                "priority": 1, "category": "HUMIDITY",
                "title": f"{len(open_alerts)} active humidity alert(s) at Harrisburg warehouse",
                "detail": open_alerts[0]["description"],
            })
        if worst:
            priorities.append({
                "priority": 2, "category": "SUPPLIER",
                "title": f"Call {worst['supplierName']} ({worst['onTimePct']}% on-time)",
                "detail": f"{worst['late']} late shipments, avg {worst['avgLateDays']} days late, {worst['inTransit']} currently in transit.",
            })
        priorities.append({
            "priority": 3, "category": "EXPIRY",
            "title": f"{exp['expiringInventoryPct']}% of warehouse units ({int(exp['unshippableUnits']):,}) unshippable within 3 weeks",
            "detail": "Use the FEFO Next-Expiring Lot API before packing holiday baskets.",
        })
        return {
            "snapshotDate": SNAP_STR,
            "warehouse": "CrunchCo Distribution Center (LOC-WARE-001, Harrisburg, PA)",
            "kpis": {
                "overallSupplierOnTimePct": sup["overallOnTimePct"],
                "worstSupplierName": worst["supplierName"] if worst else "N/A",
                "worstSupplierOnTimePct": worst["onTimePct"] if worst else 0.0,
                "expiringInventoryPct": exp["expiringInventoryPct"],
                "unshippableUnits": exp["unshippableUnits"],
                "lateSalesOrders": so["lateSalesOrders"],
                "openLateSalesOrders": so["openLateSalesOrders"],
                "totalRevenueUsd": rev["totalRevenueUsd"],
                "zonesInAlert": hum["zonesInAlert"],
                "openHumidityAlerts": len(open_alerts),
            },
            "mondayPriorities": priorities,
        }


def make_handler(store: LocalStore):
    class Handler(BaseHTTPRequestHandler):
        def _send(self, code, body, ctype="application/json"):
            raw = body.encode("utf-8") if isinstance(body, str) else body
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self):
            p = urllib.parse.urlparse(self.path)
            qs = urllib.parse.parse_qs(p.query)
            path = p.path
            prefix = "/api/rushcommand"
            if path.startswith(prefix):
                sub = path[len(prefix):] or "/"
            else:
                sub = path

            if sub in ("/", ""):
                with open(os.path.join(store.root_dir, "web", "index.html"), "r", encoding="utf-8") as f:
                    return self._send(200, f.read(), "text/html; charset=utf-8")
            if sub == "/openapi.json":
                with open(os.path.join(store.root_dir, "docs", "openapi.json"), "r", encoding="utf-8") as f:
                    return self._send(200, f.read(), "application/json; charset=utf-8")
            if sub == "/health":
                return self._send(200, json.dumps({"status": "ok", "service": "CrunchCo RushCommand (local-preview)", "namespace": "SC", "snapshotDate": SNAP_STR}))
            if sub == "/overview":
                return self._send(200, json.dumps(store.overview()))
            if sub == "/suppliers/kpi":
                return self._send(200, json.dumps(store.supplier_kpi()))
            if sub.startswith("/lots/next-expiring/"):
                item_id = urllib.parse.unquote(sub.split("/lots/next-expiring/", 1)[1])
                min_days = int(qs.get("minShelfDays", ["21"])[0])
                return self._send(200, json.dumps(store.next_expiring_lot(item_id, min_days)))
            if sub == "/lots/expiry-summary":
                return self._send(200, json.dumps(store.expiry_summary()))
            if sub == "/humidity/status":
                return self._send(200, json.dumps(store.humidity_status()))
            if sub == "/humidity/alerts":
                return self._send(200, json.dumps({"source": "local-sco-store", "count": len(store.alerts), "alerts": list(store.alerts.values())}))
            if sub == "/orders/late":
                limit = int(qs.get("limit", ["50"])[0])
                return self._send(200, json.dumps(store.late_sales_orders(limit)))
            if sub == "/revenue/by-product":
                return self._send(200, json.dumps(store.revenue_by_product()))
            return self._send(404, json.dumps({"error": "Not found", "path": sub}))

        def do_POST(self):
            p = urllib.parse.urlparse(self.path)
            qs = urllib.parse.parse_qs(p.query)
            prefix = "/api/rushcommand"
            sub = p.path[len(prefix):] if p.path.startswith(prefix) else p.path
            length = int(self.headers.get("Content-Length", "0"))
            raw_body = self.rfile.read(length).decode("utf-8") if length > 0 else "{}"

            if sub == "/humidity/ingest":
                mode = qs.get("mode", ["storm"])[0]
                return self._send(200, json.dumps(store.ingest_humidity(mode)))
            if sub.startswith("/humidity/alerts/") and sub.endswith("/ack"):
                uid = urllib.parse.unquote(sub[len("/humidity/alerts/"):-len("/ack")])
                comment = json.loads(raw_body or "{}").get("comment", "Acknowledged")
                if uid in store.alerts:
                    store.alerts[uid]["status"] = "closed"
                return self._send(200, json.dumps({"uid": uid, "status": "closed", "comment": comment}))
            if sub == "/setup/bootstrap":
                store.reload()
                return self._send(200, json.dumps({"status": "ready", "mode": "local-preview"}))
            return self._send(404, json.dumps({"error": "Not found"}))

        def log_message(self, fmt, *args):
            pass

    return Handler


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--data-dir", required=True)
    ap.add_argument("--custom-dir", required=True)
    ap.add_argument("--root-dir", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    ap.add_argument("--weather-url", default="")
    ap.add_argument("--port", type=int, default=8090)
    args = ap.parse_args()
    store = LocalStore(args.data_dir, args.custom_dir, args.root_dir, args.weather_url)
    print(f"[local-preview] Listening on http://127.0.0.1:{args.port}/api/rushcommand/", flush=True)
    HTTPServer(("127.0.0.1", args.port), make_handler(store)).serve_forever()
