/// Data Integration & SCO Issue Management for Warehouse Humidity Alerts.
Class HolidayRush.Integration.HumidityMonitor Extends %RegisteredObject
{

/// Ingest latest weather from external weather-feed (or Open-Meteo), compute zone RH%, store readings, and open SCO Issues.
ClassMethod IngestHumidityJson(mode As %String = "") As %String [ Language = python ]
{
    import iris, json, math, os, base64, urllib.request
    from datetime import datetime

    base_url = os.environ.get("RUSHCOMMAND_WEATHER_URL", "http://weather-feed:8085/weather/harrisburg")
    url = f"{base_url}?mode={mode}" if mode else base_url

    req = urllib.request.Request(url, headers={"User-Agent": "CrunchCo-RushCommand-SCO/1.0"})
    with urllib.request.urlopen(req, timeout=6) as resp:
        weather = json.loads(resp.read().decode("utf-8"))

    peak = weather.get("peak_24h") or weather.get("current") or {}
    outdoor_rh = float(peak.get("relative_humidity_2m", 78.0))
    outdoor_temp = float(peak.get("temperature_2m", 2.0))
    recorded_at = str(peak.get("time", "2026-12-11T18:00")).replace("T", " ")
    if len(recorded_at) == 16:
        recorded_at += ":00"
    source = weather.get("source", "external-weather-feed")

    def dew_point(tc, rh):
        rh = max(1.0, min(100.0, rh))
        a, b = 17.625, 243.04
        g = math.log(rh / 100.0) + (a * tc) / (b + tc)
        return round((b * g) / (a - g), 2)

    stmt = iris.sql.prepare("SELECT ZoneId, LocationId, Name, ProductCategories, MaxHumidityPct, WarningHumidityPct, TargetTempC, DraftFactor FROM HolidayRush_Data.WarehouseZone ORDER BY ZoneId")
    rs = stmt.execute()
    meta = rs._GetMetadata()
    names = [meta.columns[i].colName.lower() for i in range(1, meta.columnCount + 1)]
    zones = [{names[i]: row[i] for i in range(len(names))} for row in rs]

    created_issues = []
    ingested = []
    ts_tag = datetime.utcnow().strftime("%Y%m%d%H%M%S")

    for z in zones:
        zid = z["zoneid"]
        draft = float(z["draftfactor"] or 0.7)
        baseline = 36.0 if zid == "ZONE-B" else 40.0
        zone_rh = round(min(94.0, baseline + (outdoor_rh - baseline) * draft), 1)
        zone_temp = round(float(z["targettempc"] or 18.0) - (1.4 * draft if outdoor_rh > 70 else 0.0), 1)
        dp = dew_point(zone_temp, zone_rh)
        max_rh = float(z["maxhumiditypct"])
        warn_rh = float(z["warninghumiditypct"])
        alert = 1 if zone_rh >= warn_rh else 0

        reading_id = f"LIVE-{zid}-{ts_tag}"
        ins = iris.sql.prepare(
            "INSERT INTO HolidayRush_Data.HumidityReading "
            "(ReadingId, LocationId, ZoneId, RecordedAt, OutdoorHumidityPct, ZoneHumidityPct, TempC, DewPointC, Source, AlertTriggered) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        )
        ins.execute(reading_id, z["locationid"], zid, recorded_at, outdoor_rh, zone_rh, zone_temp, dp, source, alert)

        ingested.append({
            "readingId": reading_id,
            "zoneId": zid,
            "zoneName": z["name"],
            "outdoorHumidityPct": outdoor_rh,
            "zoneHumidityPct": zone_rh,
            "maxHumidityPct": max_rh,
            "dewPointC": dp,
            "alertTriggered": bool(alert),
        })

        if alert:
            severity = 1 if zone_rh >= max_rh else 2
            uid = f"HUM-ALERT-{zid}-{recorded_at[:10]}"
            desc = (
                f"High humidity in {zid} ({z['name']}): {zone_rh}% RH "
                f"(threshold {max_rh}% RH, outdoor {outdoor_rh}% RH, dew point {dp}C). "
                f"Protect {z['productcategories']} stock."
            )
            issue_res = iris.cls("HolidayRush.Integration.HumidityMonitor").CreateOrUpdateSCOIssue(
                uid, desc, z["locationid"], severity
            )
            created_issues.append(json.loads(issue_res))

    return json.dumps({
        "status": "ingested",
        "source": source,
        "recordedAt": recorded_at,
        "outdoorHumidityPct": outdoor_rh,
        "zonesEvaluated": len(ingested),
        "readings": ingested,
        "issuesCreatedOrUpdated": created_issues,
    })
}

/// Create or update an issue in InterSystems SCO Issue Management (/api/SC/scdata/v1/issues).
ClassMethod CreateOrUpdateSCOIssue(uid As %String, description As %String, locationId As %String, severity As %Integer = 1) As %String [ Language = python ]
{
    import json, os, base64, urllib.request, urllib.error

    payload = {
        "uid": uid,
        "description": description,
        "impactedObjectType": "Location",
        "impactedObjectId": locationId,
        "triggerType": "KPI",
        "status": "open",
        "severity": int(severity),
        "urgency": int(severity),
    }

    sco_base = os.environ.get("RUSHCOMMAND_SCO_API_BASE", "http://webgateway:80/api/SC/scdata/v1")
    user = os.environ.get("RUSHCOMMAND_SCO_USER", "superuser")
    pwd = os.environ.get("RUSHCOMMAND_SCO_PASS", "SYS")
    auth = "Basic " + base64.b64encode(f"{user}:{pwd}".encode()).decode()

    headers = {"Content-Type": "application/json", "Authorization": auth}
    data = json.dumps(payload).encode("utf-8")

    try:
        req = urllib.request.Request(f"{sco_base}/issues", data=data, headers=headers, method="POST")
        with urllib.request.urlopen(req, timeout=5) as resp:
            return json.dumps({"uid": uid, "scoApiStatus": resp.status, "mode": "created", "issue": payload})
    except urllib.error.HTTPError as e:
        if e.code in (400, 409):
            try:
                req2 = urllib.request.Request(f"{sco_base}/issues/{uid}", data=data, headers=headers, method="PUT")
                with urllib.request.urlopen(req2, timeout=5) as resp2:
                    return json.dumps({"uid": uid, "scoApiStatus": resp2.status, "mode": "updated", "issue": payload})
            except Exception as e2:
                return json.dumps({"uid": uid, "mode": "fallback", "error": str(e2), "issue": payload})
        return json.dumps({"uid": uid, "mode": "fallback", "error": f"HTTP {e.code}", "issue": payload})
    except Exception as exc:
        return json.dumps({"uid": uid, "mode": "fallback", "error": str(exc), "issue": payload})
}

/// List all humidity issues from SCO Issue Management (with fallback to triggered HumidityReading alerts).
ClassMethod ListAlertsJson() As %String [ Language = python ]
{
    import iris, json, os, base64, urllib.request

    sco_base = os.environ.get("RUSHCOMMAND_SCO_API_BASE", "http://webgateway:80/api/SC/scdata/v1")
    user = os.environ.get("RUSHCOMMAND_SCO_USER", "superuser")
    pwd = os.environ.get("RUSHCOMMAND_SCO_PASS", "SYS")
    auth = "Basic " + base64.b64encode(f"{user}:{pwd}".encode()).decode()

    alerts = []
    source = "sco-issue-api"
    try:
        req = urllib.request.Request(f"{sco_base}/issues?pageSize=100", headers={"Authorization": auth})
        with urllib.request.urlopen(req, timeout=4) as resp:
            raw = json.loads(resp.read().decode("utf-8"))
        items = raw if isinstance(raw, list) else raw.get("issues", raw.get("data", []))
        for it in items:
            uid = str(it.get("uid", ""))
            if uid.startswith("HUM-ALERT-") or "humidity" in str(it.get("description", "")).lower():
                alerts.append({
                    "uid": uid,
                    "description": it.get("description"),
                    "status": it.get("status", "open"),
                    "severity": it.get("severity", 1),
                    "impactedObjectType": it.get("impactedObjectType", "Location"),
                    "impactedObjectId": it.get("impactedObjectId", "LOC-WARE-001"),
                    "triggerType": it.get("triggerType", "KPI"),
                })
    except Exception:
        source = "humidity-reading-fallback"

    if not alerts:
        stmt = iris.sql.prepare(
            "SELECT r.ZoneId, z.Name, r.ZoneHumidityPct, z.MaxHumidityPct, r.RecordedAt, z.ProductCategories "
            "FROM HolidayRush_Data.HumidityReading r "
            "JOIN HolidayRush_Data.WarehouseZone z ON z.ZoneId = r.ZoneId "
            "WHERE r.AlertTriggered = 1 ORDER BY r.RecordedAt DESC"
        )
        rs = stmt.execute()
        seen = set()
        for row in rs:
            zid = row[0]
            if zid in seen:
                continue
            seen.add(zid)
            rh = float(row[2] or 0)
            mx = float(row[3] or 60)
            alerts.append({
                "uid": f"HUM-ALERT-{zid}-{str(row[4])[:10]}",
                "description": f"High humidity in {zid} ({row[1]}): {rh}% RH (threshold {mx}% RH). Protect {row[5]} stock.",
                "status": "open",
                "severity": 1 if rh >= mx else 2,
                "impactedObjectType": "Location",
                "impactedObjectId": "LOC-WARE-001",
                "triggerType": "KPI",
            })

    return json.dumps({"source": source, "count": len(alerts), "alerts": alerts})
}

/// Acknowledge / close an SCO Humidity Issue via /api/SC/scbi/v1/closeissue/{uid}.
ClassMethod AcknowledgeAlertJson(uid As %String, comment As %String = "Acknowledged by Sam on Monday morning") As %String [ Language = python ]
{
    import json, os, base64, urllib.request

    scbi_base = os.environ.get("RUSHCOMMAND_SCBI_API_BASE", "http://webgateway:80/api/SC/scbi/v1")
    user = os.environ.get("RUSHCOMMAND_SCO_USER", "superuser")
    pwd = os.environ.get("RUSHCOMMAND_SCO_PASS", "SYS")
    auth = "Basic " + base64.b64encode(f"{user}:{pwd}".encode()).decode()

    data = json.dumps({"comment": comment}).encode("utf-8")
    try:
        req = urllib.request.Request(
            f"{scbi_base}/closeissue/{uid}",
            data=data,
            headers={"Content-Type": "application/json", "Authorization": auth},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=5) as resp:
            return json.dumps({"uid": uid, "status": "closed", "comment": comment, "scoApiStatus": resp.status})
    except Exception as exc:
        return json.dumps({"uid": uid, "status": "acknowledged_local", "comment": comment, "note": str(exc)})
}

}
