/// Embedded Python analytics engine querying InterSystems SCO (SC_Data) and HolidayRush_Data tables.
Class HolidayRush.Analytics.PythonEngine Extends %RegisteredObject
{

ClassMethod GetSnapshotDate() As %String
{
    Set d = $System.Util.GetEnviron("RUSHCOMMAND_SNAPSHOT_DATE")
    Quit $Select(d'="":d, 1:"2026-12-11")
}

/// Helper: execute SQL and return list of dicts with lowercase keys.
ClassMethod RunQuery(sql As %String) As %SYS.Python [ Language = python ]
{
    import iris
    rs = iris.sql.exec(sql)
    cols = [c[0].lower() for c in rs.ResultSet._GetMetadata().columns] if hasattr(rs, "ResultSet") else None
    rows = []
    if cols is None:
        # Fallback: iterate ResultSet directly using iris.sql.prepare
        stmt = iris.sql.prepare(sql)
        rset = stmt.execute()
        meta = rset._GetMetadata()
        col_names = [meta.columns[i].colName.lower() for i in range(1, meta.columnCount + 1)]
        for row in rset:
            rows.append({col_names[i]: row[i] for i in range(len(col_names))})
        return rows
    for row in rs:
        rows.append({cols[i]: row[i] for i in range(len(cols))})
    return rows
}

/// Task 1: Supplier On-Time Delivery KPI (using SC_Data.SupplyShipment, SC_Data.PurchaseOrder, SC_Data.Supplier).
ClassMethod GetSupplierKPIJson() As %String [ Language = python ]
{
    import iris, json, os
    from collections import defaultdict
    from datetime import datetime

    snap_str = os.environ.get("RUSHCOMMAND_SNAPSHOT_DATE", "2026-12-11")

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

    def query_dicts(sql):
        stmt = iris.sql.prepare(sql)
        rs = stmt.execute()
        meta = rs._GetMetadata()
        names = [meta.columns[i].colName.lower() for i in range(1, meta.columnCount + 1)]
        return [{names[i]: row[i] for i in range(len(names))} for row in rs]

    def pick(row, *candidates):
        for c in candidates:
            if c in row and row[c] not in (None, ""):
                return row[c]
        return None

    suppliers_rows = query_dicts("SELECT * FROM SC_Data.Supplier")
    sup_meta = {}
    for r in suppliers_rows:
        uid = pick(r, "uid", "id")
        if uid:
            sup_meta[uid] = {
                "name": pick(r, "name") or uid,
                "type": pick(r, "type") or "standard",
                "status": pick(r, "status") or "Active",
            }

    po_rows = query_dicts("SELECT * FROM SC_Data.PurchaseOrder")
    po_stats = defaultdict(lambda: {"poCount": 0, "poValue": 0.0, "openPOs": 0})
    for r in po_rows:
        sid = pick(r, "supplierid", "supplier_id")
        if not sid:
            continue
        po_stats[sid]["poCount"] += 1
        po_stats[sid]["poValue"] += float(pick(r, "ordervalue", "order_value") or 0.0)
        if str(pick(r, "orderstatus", "status") or "").lower() == "open":
            po_stats[sid]["openPOs"] += 1

    ship_rows = query_dicts("SELECT * FROM SC_Data.SupplyShipment")
    stats = defaultdict(lambda: {"delivered": 0, "onTime": 0, "late": 0, "inTransit": 0, "lateDays": []})
    for r in ship_rows:
        sid = pick(r, "supplierid", "supplier_id")
        if not sid:
            continue
        dd = parse_dt(pick(r, "actualtimeofarrival", "deliverydate", "actualdeliverydate"))
        com = parse_dt(pick(r, "committedtimeofarrival", "committeddeliverydate"))
        req = parse_dt(pick(r, "requestedtimeofarrival", "requesteddeliverydate"))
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

    result = []
    total_del = 0
    total_ot = 0
    for sid in sorted(set(list(sup_meta.keys()) + list(stats.keys()))):
        st = stats[sid]
        meta = sup_meta.get(sid, {"name": sid, "type": "standard", "status": "Active"})
        po = po_stats[sid]
        delivered = st["delivered"]
        on_time = st["onTime"]
        late = st["late"]
        total_del += delivered
        total_ot += on_time
        ot_pct = round(100.0 * on_time / delivered, 1) if delivered else 0.0
        avg_late = round(sum(st["lateDays"]) / len(st["lateDays"]), 1) if st["lateDays"] else 0.0
        if ot_pct < 58.0:
            risk = "HIGH"
            action = "Escalate today: add 3-day safety buffer and verify in-transit ETAs"
        elif ot_pct < 65.0:
            risk = "MEDIUM"
            action = "Monitor open POs and confirm dock appointments 48h ahead"
        else:
            risk = "LOW"
            action = "Preferred backup supplier for urgent holiday replenishment"
        result.append({
            "supplierId": sid,
            "supplierName": meta["name"],
            "supplierType": meta["type"],
            "delivered": delivered,
            "onTime": on_time,
            "late": late,
            "onTimePct": ot_pct,
            "avgLateDays": avg_late,
            "inTransit": st["inTransit"],
            "poCount": po["poCount"],
            "openPOs": po["openPOs"],
            "poValueUsd": round(po["poValue"], 2),
            "riskTier": risk,
            "recommendedAction": action,
        })

    result.sort(key=lambda x: x["onTimePct"])
    overall_pct = round(100.0 * total_ot / total_del, 1) if total_del else 0.0
    return json.dumps({
        "snapshotDate": snap_str,
        "overallOnTimePct": overall_pct,
        "totalDelivered": total_del,
        "totalOnTime": total_ot,
        "totalLate": total_del - total_ot,
        "suppliers": result,
    })
}

/// Task 2: Next-Expiring Lot API (FEFO: skips expired lots and lots expiring within minShelfDays, default 21 days).
ClassMethod GetNextExpiringLotJson(itemId As %String, minShelfDays As %Integer = 21) As %String [ Language = python ]
{
    import iris, json, os
    from datetime import datetime, timedelta

    snap_str = os.environ.get("RUSHCOMMAND_SNAPSHOT_DATE", "2026-12-11")
    snap_date = datetime.strptime(snap_str, "%Y-%m-%d")
    cutoff = snap_date + timedelta(days=int(minShelfDays or 21))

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

    def query_dicts(sql, *params):
        stmt = iris.sql.prepare(sql)
        rs = stmt.execute(*params)
        meta = rs._GetMetadata()
        names = [meta.columns[i].colName.lower() for i in range(1, meta.columnCount + 1)]
        return [{names[i]: row[i] for i in range(len(names))} for row in rs]

    def pick(row, *candidates):
        for c in candidates:
            if c in row and row[c] not in (None, ""):
                return row[c]
        return None

    prod_rows = query_dicts("SELECT * FROM SC_Data.Product WHERE uid = ?", itemId)
    prod_name = pick(prod_rows[0], "name") if prod_rows else itemId
    prod_cat = pick(prod_rows[0], "category") if prod_rows else "Unknown"

    zone_rows = query_dicts("SELECT LotId, ZoneId, RackBin, MoistureSensitivity FROM HolidayRush_Data.LotZoneMap WHERE ProductId = ?", itemId)
    zone_map = {r["lotid"]: r for r in zone_rows}

    inv_rows = query_dicts("SELECT * FROM SC_Data.ProductInventory WHERE productId = ?", itemId)
    eligible = []
    skipped = []

    for r in inv_rows:
        lot_id = pick(r, "uid", "id")
        qty = float(pick(r, "quantity") or 0.0)
        uom = pick(r, "quantityuom", "uom") or "Each"
        loc = pick(r, "sitelocationid", "locationid") or "LOC-WARE-001"
        exp_raw = pick(r, "expirationdate")
        exp_dt = parse_dt(exp_raw)
        days_left = (exp_dt - snap_date).days if exp_dt else None
        z = zone_map.get(lot_id, {})

        entry = {
            "lotId": lot_id,
            "productId": itemId,
            "productName": prod_name,
            "locationId": loc,
            "quantity": qty,
            "uom": uom,
            "expirationDate": exp_dt.strftime("%Y-%m-%d %H:%M:%S") if exp_dt else None,
            "daysUntilExpiry": days_left,
            "zoneId": z.get("zoneid", "UNASSIGNED"),
            "rackBin": z.get("rackbin", "N/A"),
            "moistureSensitivity": z.get("moisturesensitivity", "Medium"),
        }

        if qty <= 0:
            entry["skipReason"] = "OUT_OF_STOCK"
            skipped.append(entry)
        elif exp_dt is None:
            eligible.append(entry)
        elif exp_dt < snap_date:
            entry["skipReason"] = "EXPIRED"
            skipped.append(entry)
        elif exp_dt < cutoff:
            entry["skipReason"] = "EXPIRING_WITHIN_MIN_SHELF_LIFE"
            skipped.append(entry)
        else:
            eligible.append(entry)

    eligible.sort(key=lambda x: (x["expirationDate"] or "9999-12-31", x["lotId"]))
    skipped.sort(key=lambda x: (x["expirationDate"] or "9999-12-31", x["lotId"]))

    return json.dumps({
        "snapshotDate": snap_str,
        "minShelfDays": int(minShelfDays or 21),
        "shippableCutoffDate": cutoff.strftime("%Y-%m-%d"),
        "productId": itemId,
        "productName": prod_name,
        "category": prod_cat,
        "nextLot": eligible[0] if eligible else None,
        "eligibleLotCount": len(eligible),
        "eligibleLots": eligible,
        "skippedLotCount": len(skipped),
        "skippedLots": skipped,
    })
}

/// Inventory Expiry Summary across all products and lots as of snapshot date.
ClassMethod GetExpirySummaryJson() As %String [ Language = python ]
{
    import iris, json, os
    from datetime import datetime, timedelta

    snap_str = os.environ.get("RUSHCOMMAND_SNAPSHOT_DATE", "2026-12-11")
    snap_date = datetime.strptime(snap_str, "%Y-%m-%d")
    cutoff_3w = snap_date + timedelta(days=21)
    cutoff_60d = snap_date + timedelta(days=60)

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

    def query_dicts(sql):
        stmt = iris.sql.prepare(sql)
        rs = stmt.execute()
        meta = rs._GetMetadata()
        names = [meta.columns[i].colName.lower() for i in range(1, meta.columnCount + 1)]
        return [{names[i]: row[i] for i in range(len(names))} for row in rs]

    def pick(row, *candidates):
        for c in candidates:
            if c in row and row[c] not in (None, ""):
                return row[c]
        return None

    prods = {pick(r, "uid", "id"): pick(r, "name") for r in query_dicts("SELECT * FROM SC_Data.Product")}
    inv = query_dicts("SELECT * FROM SC_Data.ProductInventory")

    buckets = {
        "expired": {"lots": 0, "units": 0.0},
        "expiringWithin3Weeks": {"lots": 0, "units": 0.0},
        "shippable3wTo60d": {"lots": 0, "units": 0.0},
        "safe60dPlus": {"lots": 0, "units": 0.0},
    }
    total_units = 0.0
    by_product = {}

    for r in inv:
        pid = pick(r, "productid")
        qty = float(pick(r, "quantity") or 0.0)
        exp = parse_dt(pick(r, "expirationdate"))
        total_units += qty
        if exp and exp < snap_date:
            b = "expired"
        elif exp and exp < cutoff_3w:
            b = "expiringWithin3Weeks"
        elif exp and exp < cutoff_60d:
            b = "shippable3wTo60d"
        else:
            b = "safe60dPlus"
        buckets[b]["lots"] += 1
        buckets[b]["units"] += qty

        p = by_product.setdefault(pid, {
            "productId": pid,
            "productName": prods.get(pid, pid),
            "totalUnits": 0.0,
            "unshippableUnits": 0.0,
            "shippableUnits": 0.0,
            "lotCount": 0,
        })
        p["totalUnits"] += qty
        p["lotCount"] += 1
        if b in ("expired", "expiringWithin3Weeks"):
            p["unshippableUnits"] += qty
        else:
            p["shippableUnits"] += qty

    unshippable = buckets["expired"]["units"] + buckets["expiringWithin3Weeks"]["units"]
    expiring_pct = round(100.0 * unshippable / total_units, 1) if total_units else 0.0

    prod_list = sorted(by_product.values(), key=lambda x: -x["unshippableUnits"])
    return json.dumps({
        "snapshotDate": snap_str,
        "shippableCutoffDate": cutoff_3w.strftime("%Y-%m-%d"),
        "totalLots": len(inv),
        "totalUnits": round(total_units, 1),
        "unshippableUnits": round(unshippable, 1),
        "expiringInventoryPct": expiring_pct,
        "buckets": buckets,
        "byProduct": prod_list,
    })
}

/// Task 3: Warehouse Zone Humidity status, recent trend, and at-risk lots.
ClassMethod GetHumidityStatusJson() As %String [ Language = python ]
{
    import iris, json

    def query_dicts(sql):
        stmt = iris.sql.prepare(sql)
        rs = stmt.execute()
        meta = rs._GetMetadata()
        names = [meta.columns[i].colName.lower() for i in range(1, meta.columnCount + 1)]
        return [{names[i]: row[i] for i in range(len(names))} for row in rs]

    zones = query_dicts("SELECT ZoneId, LocationId, Name, ProductCategories, MaxHumidityPct, WarningHumidityPct, TargetTempC, DraftFactor, Notes FROM HolidayRush_Data.WarehouseZone ORDER BY ZoneId")
    readings = query_dicts("SELECT ReadingId, ZoneId, RecordedAt, OutdoorHumidityPct, ZoneHumidityPct, TempC, DewPointC, Source, AlertTriggered FROM HolidayRush_Data.HumidityReading ORDER BY RecordedAt DESC")
    lot_counts = query_dicts("SELECT ZoneId, COUNT(*) AS Cnt FROM HolidayRush_Data.LotZoneMap GROUP BY ZoneId")
    lot_by_zone = {r["zoneid"]: int(r["cnt"] or 0) for r in lot_counts}

    latest_by_zone = {}
    history_by_zone = {}
    for r in readings:
        zid = r["zoneid"]
        if zid not in latest_by_zone:
            latest_by_zone[zid] = r
        hist = history_by_zone.setdefault(zid, [])
        if len(hist) < 24:
            hist.append({
                "recordedAt": str(r["recordedat"]),
                "zoneHumidityPct": float(r["zonehumiditypct"] or 0),
                "outdoorHumidityPct": float(r["outdoorhumiditypct"] or 0),
                "tempC": float(r["tempc"] or 0),
                "dewPointC": float(r["dewpointc"] or 0),
            })

    zone_out = []
    breach_count = 0
    for z in zones:
        zid = z["zoneid"]
        lat = latest_by_zone.get(zid)
        cur_rh = float(lat["zonehumiditypct"]) if lat else 42.0
        out_rh = float(lat["outdoorhumiditypct"]) if lat else 50.0
        temp_c = float(lat["tempc"]) if lat else float(z["targettempc"] or 18.0)
        dew_c = float(lat["dewpointc"]) if lat else 8.0
        max_rh = float(z["maxhumiditypct"])
        warn_rh = float(z["warninghumiditypct"])
        if cur_rh >= max_rh:
            status = "CRITICAL"
            breach_count += 1
        elif cur_rh >= warn_rh:
            status = "WARNING"
            breach_count += 1
        else:
            status = "NORMAL"

        zone_out.append({
            "zoneId": zid,
            "locationId": z["locationid"],
            "name": z["name"],
            "productCategories": z["productcategories"],
            "maxHumidityPct": max_rh,
            "warningHumidityPct": warn_rh,
            "currentHumidityPct": cur_rh,
            "outdoorHumidityPct": out_rh,
            "tempC": temp_c,
            "dewPointC": dew_c,
            "draftFactor": float(z["draftfactor"] or 0.7),
            "status": status,
            "atRiskLots": lot_by_zone.get(zid, 0) if status != "NORMAL" else 0,
            "totalLots": lot_by_zone.get(zid, 0),
            "lastRecordedAt": str(lat["recordedat"]) if lat else None,
            "notes": z["notes"],
            "trend24h": list(reversed(history_by_zone.get(zid, []))),
        })

    return json.dumps({
        "locationId": "LOC-WARE-001",
        "locationName": "CrunchCo Distribution Center, Harrisburg, PA",
        "zonesInAlert": breach_count,
        "zones": zone_out,
    })
}

/// Task 4 helper: Late Sales Orders and Revenue by Product.
ClassMethod GetLateSalesOrdersJson(limit As %Integer = 50) As %String [ Language = python ]
{
    import iris, json, os
    from datetime import datetime

    snap_str = os.environ.get("RUSHCOMMAND_SNAPSHOT_DATE", "2026-12-11")
    snap_date = datetime.strptime(snap_str, "%Y-%m-%d")

    def parse_dt(val):
        if not val:
            return None
        s = str(val).strip()[:10]
        try:
            return datetime.strptime(s, "%Y-%m-%d")
        except Exception:
            return None

    def query_dicts(sql):
        stmt = iris.sql.prepare(sql)
        rs = stmt.execute()
        meta = rs._GetMetadata()
        names = [meta.columns[i].colName.lower() for i in range(1, meta.columnCount + 1)]
        return [{names[i]: row[i] for i in range(len(names))} for row in rs]

    def pick(row, *candidates):
        for c in candidates:
            if c in row and row[c] not in (None, ""):
                return row[c]
        return None

    custs = {pick(r, "uid", "id"): pick(r, "name") for r in query_dicts("SELECT * FROM SC_Data.Customer")}
    orders = query_dicts("SELECT * FROM SC_Data.SalesOrder")

    late_orders = []
    open_late = 0
    total_late_value = 0.0
    for r in orders:
        status = str(pick(r, "orderstatus", "status") or "")
        req = parse_dt(pick(r, "requesteddeliverydate"))
        com = parse_dt(pick(r, "committeddeliverydate"))
        val = float(pick(r, "ordervalue") or 0.0)
        is_late = False
        days_late = 0
        if status == "Open" and req and req < snap_date:
            is_late = True
            days_late = (snap_date - req).days
        elif com and req and com > req:
            is_late = True
            days_late = (com - req).days
        if is_late:
            if status == "Open":
                open_late += 1
            total_late_value += val
            cid = pick(r, "customerid")
            late_orders.append({
                "orderId": pick(r, "uid", "id"),
                "customerId": cid,
                "customerName": custs.get(cid, cid),
                "status": status,
                "orderValueUsd": round(val, 2),
                "requestedDeliveryDate": req.strftime("%Y-%m-%d") if req else None,
                "committedDeliveryDate": com.strftime("%Y-%m-%d") if com else None,
                "daysLate": days_late,
            })

    late_orders.sort(key=lambda x: (-1 if x["status"] == "Open" else 0, -x["daysLate"], -x["orderValueUsd"]))
    return json.dumps({
        "snapshotDate": snap_str,
        "totalSalesOrders": len(orders),
        "lateSalesOrders": len(late_orders),
        "openLateSalesOrders": open_late,
        "lateOrderValueUsd": round(total_late_value, 2),
        "orders": late_orders[: int(limit or 50)],
    })
}

/// Revenue by Product from SC_Data.SalesOrderLine.
ClassMethod GetRevenueByProductJson() As %String [ Language = python ]
{
    import iris, json
    from collections import defaultdict

    def query_dicts(sql):
        stmt = iris.sql.prepare(sql)
        rs = stmt.execute()
        meta = rs._GetMetadata()
        names = [meta.columns[i].colName.lower() for i in range(1, meta.columnCount + 1)]
        return [{names[i]: row[i] for i in range(len(names))} for row in rs]

    def pick(row, *candidates):
        for c in candidates:
            if c in row and row[c] not in (None, ""):
                return row[c]
        return None

    prods = {pick(r, "uid", "id"): r for r in query_dicts("SELECT * FROM SC_Data.Product")}
    lines = query_dicts("SELECT * FROM SC_Data.SalesOrderLine")
    agg = defaultdict(lambda: {"revenueUsd": 0.0, "units": 0.0, "lineCount": 0})
    total_rev = 0.0
    for r in lines:
        pid = pick(r, "productid")
        val = float(pick(r, "value", "ordervalue") or 0.0)
        qty = float(pick(r, "quantity") or 0.0)
        agg[pid]["revenueUsd"] += val
        agg[pid]["units"] += qty
        agg[pid]["lineCount"] += 1
        total_rev += val

    items = []
    for pid, st in agg.items():
        p = prods.get(pid, {})
        items.append({
            "productId": pid,
            "productName": pick(p, "name") or pid,
            "category": pick(p, "category") or "Gift Basket",
            "revenueUsd": round(st["revenueUsd"], 2),
            "unitsOrdered": int(st["units"]),
            "lineCount": st["lineCount"],
            "sharePct": round(100.0 * st["revenueUsd"] / total_rev, 1) if total_rev else 0.0,
        })
    items.sort(key=lambda x: -x["revenueUsd"])
    return json.dumps({
        "totalRevenueUsd": round(total_rev, 2),
        "products": items,
    })
}

/// Executive Monday-Morning Overview combining all 4 tasks on one screen.
ClassMethod GetOverviewJson() As %String [ Language = python ]
{
    import iris, json

    sup = json.loads(iris.cls("HolidayRush.Analytics.PythonEngine").GetSupplierKPIJson())
    exp = json.loads(iris.cls("HolidayRush.Analytics.PythonEngine").GetExpirySummaryJson())
    hum = json.loads(iris.cls("HolidayRush.Analytics.PythonEngine").GetHumidityStatusJson())
    so = json.loads(iris.cls("HolidayRush.Analytics.PythonEngine").GetLateSalesOrdersJson(10))
    rev = json.loads(iris.cls("HolidayRush.Analytics.PythonEngine").GetRevenueByProductJson())
    alerts = json.loads(iris.cls("HolidayRush.Integration.HumidityMonitor").ListAlertsJson())

    worst = sup["suppliers"][0] if sup["suppliers"] else None
    open_alerts = [a for a in alerts.get("alerts", []) if str(a.get("status", "")).lower() != "closed"]

    priorities = []
    if open_alerts:
        priorities.append({
            "priority": 1,
            "category": "HUMIDITY",
            "title": f"{len(open_alerts)} active humidity alert(s) at Harrisburg warehouse",
            "detail": open_alerts[0].get("description", "Check drafty warehouse zones"),
        })
    if worst:
        priorities.append({
            "priority": 2,
            "category": "SUPPLIER",
            "title": f"Call {worst['supplierName']} ({worst['onTimePct']}% on-time)",
            "detail": f"{worst['late']} late shipments, avg {worst['avgLateDays']} days late, {worst['inTransit']} currently in transit.",
        })
    priorities.append({
        "priority": 3,
        "category": "EXPIRY",
        "title": f"{exp['expiringInventoryPct']}% of warehouse units ({int(exp['unshippableUnits']):,}) unshippable within 3 weeks",
        "detail": "Use the FEFO Next-Expiring Lot API before packing holiday baskets.",
    })

    return json.dumps({
        "snapshotDate": sup["snapshotDate"],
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
    })
}

}
