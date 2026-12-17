#!/usr/bin/env python3
"""
End-to-end API & business-rule test suite for CrunchCo RushCommand.
Works against both InterSystems SCO Docker (http://localhost:52773/api/rushcommand)
and the local verification preview server (http://127.0.0.1:8090/api/rushcommand).
"""
import argparse
import json
import sys
import urllib.request


def req(base: str, path: str, method: str = "GET", body=None):
    url = base.rstrip("/") + path
    data = json.dumps(body).encode("utf-8") if body is not None else None
    headers = {"Content-Type": "application/json"} if body is not None else {}
    r = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(r, timeout=10) as resp:
        raw = resp.read().decode("utf-8")
        return resp.status, resp.headers.get("Content-Type", ""), raw


def run_tests(base: str):
    passed = 0

    def check(name, cond, detail=""):
        nonlocal passed
        if not cond:
            print(f"[FAIL] {name}: {detail}")
            sys.exit(1)
        passed += 1
        print(f"[PASS] {name}")

    # 1. Health
    code, _, raw = req(base, "/health")
    h = json.loads(raw)
    check("GET /health returns 200 and snapshotDate 2026-12-11", code == 200 and h["status"] == "ok" and h["snapshotDate"] == "2026-12-11", raw)

    # 2. Dashboard HTML & OpenAPI spec
    code, ctype, html = req(base, "/")
    check("GET / serves dashboard HTML", code == 200 and "CrunchCo RushCommand" in html and "text/html" in ctype)
    code, _, spec_raw = req(base, "/openapi.json")
    spec = json.loads(spec_raw)
    check("GET /openapi.json returns valid OpenAPI 3.0.3 spec", code == 200 and spec["openapi"] == "3.0.3" and "/lots/next-expiring/{itemId}" in spec["paths"])

    # 3. Overview
    code, _, raw = req(base, "/overview")
    ov = json.loads(raw)
    check("GET /overview returns KPIs and Monday priorities", code == 200 and len(ov["mondayPriorities"]) >= 2 and ov["kpis"]["totalRevenueUsd"] > 0)

    # 4. Task 1: Supplier OTIF KPI
    code, _, raw = req(base, "/suppliers/kpi")
    sup = json.loads(raw)
    check("GET /suppliers/kpi returns all 6 CrunchCo suppliers", code == 200 and len(sup["suppliers"]) == 6, f"got {len(sup['suppliers'])}")
    check("Suppliers sorted ascending by onTimePct (worst first)", sup["suppliers"][0]["onTimePct"] <= sup["suppliers"][-1]["onTimePct"])
    check("Worst supplier is SUP-0001 (North Pole Confections ~55.6%)", sup["suppliers"][0]["supplierId"] == "SUP-0001" and 50.0 < sup["suppliers"][0]["onTimePct"] < 60.0)

    # 5. Task 2: FEFO Next-Expiring Lot API (skips expired and <3 week lots)
    code, _, raw = req(base, "/lots/next-expiring/PART001?minShelfDays=21")
    lot = json.loads(raw)
    check("GET /lots/next-expiring/PART001 enforces 3-week cutoff (2027-01-01)", code == 200 and lot["shippableCutoffDate"] == "2027-01-01")
    if lot["nextLot"]:
        check("Returned nextLot expires on or after 2027-01-01 with qty > 0", lot["nextLot"]["expirationDate"][:10] >= "2027-01-01" and lot["nextLot"]["quantity"] > 0)
        check("Returned nextLot includes physical warehouse zone & rack from custom dataset", lot["nextLot"]["zoneId"].startswith("ZONE-"))
    for s in lot["skippedLots"]:
        check(f"Skipped lot {s['lotId'][:8]} has valid skipReason", s["skipReason"] in ("EXPIRED", "EXPIRING_WITHIN_MIN_SHELF_LIFE", "OUT_OF_STOCK"))

    # 6. Inventory Expiry Summary
    code, _, raw = req(base, "/lots/expiry-summary")
    exp = json.loads(raw)
    check("GET /lots/expiry-summary totals 120 lots", code == 200 and exp["totalLots"] == 120 and exp["expiringInventoryPct"] > 40.0)

    # 7. Task 3: Humidity Status, Ingest & SCO Issue Ack
    code, _, raw = req(base, "/humidity/status")
    hum = json.loads(raw)
    check("GET /humidity/status returns 4 custom warehouse zones", code == 200 and len(hum["zones"]) == 4)

    code, _, raw = req(base, "/humidity/ingest?mode=storm", method="POST")
    ing = json.loads(raw)
    check("POST /humidity/ingest?mode=storm evaluates all 4 zones & triggers alerts", code == 200 and ing["zonesEvaluated"] == 4 and len(ing["issuesCreatedOrUpdated"]) >= 1)

    code, _, raw = req(base, "/humidity/alerts")
    al = json.loads(raw)
    check("GET /humidity/alerts lists open humidity issues", code == 200 and al["count"] >= 1)
    first_uid = al["alerts"][0]["uid"]

    code, _, raw = req(base, f"/humidity/alerts/{first_uid}/ack", method="POST", body={"comment": "Verified by automated test"})
    ack = json.loads(raw)
    check("POST /humidity/alerts/:uid/ack closes SCO issue", code == 200 and ack["status"] in ("closed", "acknowledged_local"))

    # 8. Task 4: Late Sales Orders & Revenue by Product
    code, _, raw = req(base, "/orders/late?limit=15")
    so = json.loads(raw)
    check("GET /orders/late returns CrunchCo late orders", code == 200 and so["totalSalesOrders"] == 3620 and so["lateSalesOrders"] > 0 and len(so["orders"]) == 15)

    code, _, raw = req(base, "/revenue/by-product")
    rev = json.loads(raw)
    check("GET /revenue/by-product returns 8 gift basket products", code == 200 and len(rev["products"]) == 8 and rev["totalRevenueUsd"] > 100000)

    print(f"\nALL {passed} TESTS PASSED!")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://localhost:52773/api/rushcommand")
    args = ap.parse_args()
    run_tests(args.base_url)
