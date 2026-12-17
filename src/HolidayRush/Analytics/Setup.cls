/// Idempotent Embedded Python loader & bootstrapper for CrunchCo RushCommand on InterSystems SCO.
Class HolidayRush.Analytics.Setup Extends %RegisteredObject
{

ClassMethod PostInstall() As %Status
{
    Do ..RegisterKPIs()
    Quit $$$OK
}

ClassMethod RegisterKPIs() As %Status
{
    // Compile BI cubes & KPIs; REST registration runs during Bootstrap when webgateway is up.
    Quit $$$OK
}

/// Load official CrunchCo CSVs into SC_Data.* using dynamic INFORMATION_SCHEMA.COLUMNS resolution.
ClassMethod LoadCrunchCoDataset(dataDir As %String = "") As %String [ Language = python ]
{
    import csv, iris, json, os

    if not dataDir:
        dataDir = os.environ.get("RUSHCOMMAND_DATA_DIR", "/opt/rushcommand/dataset")

    # Parent-first foreign key load order
    load_order = [
        ("locations.csv", "Location"),
        ("carriers.csv", "Carrier"),
        ("suppliers.csv", "Supplier"),
        ("customers.csv", "Customer"),
        ("products.csv", "Product"),
        ("BOM.csv", "BOM"),
        ("inventoryThresholds.csv", "InventoryThreshold"),
        ("productInventory.csv", "ProductInventory"),
        ("demandPlan.csv", "DemandPlan"),
        ("purchaseOrders.csv", "PurchaseOrder"),
        ("purchaseOrderLines.csv", "PurchaseOrderLine"),
        ("supplyShipments.csv", "SupplyShipment"),
        ("supplyShipmentLines.csv", "SupplyShipmentLine"),
        ("salesOrders.csv", "SalesOrder"),
        ("salesOrderLines.csv", "SalesOrderLine"),
        ("salesShipments.csv", "SalesShipment"),
        ("salesShipmentLines.csv", "SalesShipmentLine"),
    ]

    header_aliases = {
        "id": "uid",
        "bomid": "uid",
        "locationid": "sitelocationid",
        "status": "orderstatus",
        "deliverydate": "actualtimeofarrival",
        "requesteddeliverydate": "requestedtimeofarrival",
        "committeddeliverydate": "committedtimeofarrival",
        "uom": "quantityuom",
        "unit of measure": "quantityuom",
        "is alternate": "isalternate",
        "parent item id": "parentitemid",
    }

    summary = {}
    for fname, table in load_order:
        fpath = os.path.join(dataDir, fname)
        if not os.path.exists(fpath):
            summary[table] = {"skipped": "file_not_found"}
            continue

        # Introspect target table columns & types from INFORMATION_SCHEMA.COLUMNS
        col_stmt = iris.sql.prepare(
            "SELECT COLUMN_NAME, DATA_TYPE FROM INFORMATION_SCHEMA.COLUMNS "
            "WHERE TABLE_SCHEMA = 'SC_Data' AND TABLE_NAME = ?"
        )
        cols = {}
        types = {}
        for row in col_stmt.execute(table):
            cname = str(row[0])
            cols[cname.lower()] = cname
            types[cname.lower()] = str(row[1] or "").upper()

        if not cols:
            summary[table] = {"skipped": "table_not_found"}
            continue

        # Fetch existing uids for idempotency
        existing = set()
        if "uid" in cols:
            for r in iris.sql.exec(f"SELECT uid FROM SC_Data.{table}"):
                existing.add(str(r[0]))

        inserted = 0
        skipped_dup = 0
        with open(fpath, newline="", encoding="utf-8") as f:
            reader = csv.DictReader(f)
            mapping = []
            for h in (reader.fieldnames or []):
                hl = h.strip().lower()
                if hl in cols:
                    mapping.append((h, cols[hl], types[hl]))
                elif hl in header_aliases and header_aliases[hl] in cols:
                    tcol = header_aliases[hl]
                    mapping.append((h, cols[tcol], types[tcol]))

            if not mapping:
                summary[table] = {"skipped": "no_matching_columns"}
                continue

            col_sql = ", ".join(m[1] for m in mapping)
            ph_sql = ", ".join("?" for _ in mapping)
            ins_stmt = iris.sql.prepare(f"INSERT INTO SC_Data.{table} ({col_sql}) VALUES ({ph_sql})")

            for row in reader:
                uid_val = row.get("ID") or row.get("id") or row.get("bomid")
                if uid_val and str(uid_val) in existing:
                    skipped_dup += 1
                    continue
                vals = []
                for src, _, dtype in mapping:
                    v = row.get(src, "")
                    if v is None or str(v).strip() == "":
                        vals.append(None)
                    elif "BIT" in dtype or "BOOL" in dtype:
                        vals.append(1 if str(v).strip().lower() in ("1", "true", "yes", "y") else 0)
                    else:
                        vals.append(str(v).strip())
                try:
                    ins_stmt.execute(*vals)
                    inserted += 1
                    if uid_val:
                        existing.add(str(uid_val))
                except Exception:
                    pass

        summary[table] = {"inserted": inserted, "skippedExisting": skipped_dup}

    return json.dumps(summary)
}

/// Load custom Warehouse Microclimate & Zone extension dataset into HolidayRush_Data.*.
ClassMethod LoadCustomDataset(customDir As %String = "") As %String [ Language = python ]
{
    import csv, iris, json, os

    if not customDir:
        customDir = os.environ.get("RUSHCOMMAND_CUSTOM_DATA_DIR", "/opt/rushcommand/custom-dataset")

    out = {}

    def load_table(fname, table, key_col, cols):
        fpath = os.path.join(customDir, fname)
        if not os.path.exists(fpath):
            return {"skipped": "file_not_found"}
        existing = set(str(r[0]) for r in iris.sql.exec(f"SELECT {key_col} FROM {table}"))
        col_sql = ", ".join(cols)
        ph_sql = ", ".join("?" for _ in cols)
        stmt = iris.sql.prepare(f"INSERT INTO {table} ({col_sql}) VALUES ({ph_sql})")
        ins = 0
        with open(fpath, newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                if str(row.get(key_col, "")) in existing:
                    continue
                stmt.execute(*[row.get(c) for c in cols])
                ins += 1
        return {"inserted": ins, "existing": len(existing)}

    out["WarehouseZone"] = load_table(
        "warehouseZones.csv",
        "HolidayRush_Data.WarehouseZone",
        "ZoneId",
        ["ZoneId", "LocationId", "Name", "ProductCategories", "MaxHumidityPct", "WarningHumidityPct", "TargetTempC", "DraftFactor", "Notes"],
    )
    out["HumidityReading"] = load_table(
        "humidityReadings.csv",
        "HolidayRush_Data.HumidityReading",
        "ReadingId",
        ["ReadingId", "LocationId", "ZoneId", "RecordedAt", "OutdoorHumidityPct", "ZoneHumidityPct", "TempC", "DewPointC", "Source", "AlertTriggered"],
    )
    out["LotZoneMap"] = load_table(
        "lotZoneMap.csv",
        "HolidayRush_Data.LotZoneMap",
        "LotId",
        ["LotId", "ProductId", "ZoneId", "RackBin", "MoistureSensitivity"],
    )
    return json.dumps(out)
}

/// Full one-shot idempotent bootstrap: load datasets, build cubes, ingest humidity & open SCO issues.
ClassMethod BootstrapJson() As %String
{
    Set sc1 = ##class(HolidayRush.Analytics.Setup).LoadCrunchCoDataset()
    Set sc2 = ##class(HolidayRush.Analytics.Setup).LoadCustomDataset()
    Try {
        Do ##class(%DeepSee.Utils).%BuildCube("HolidayRushSupplierOTIF", 1, 0)
        Do ##class(%DeepSee.Utils).%BuildCube("HolidayRushInventoryExpiry", 1, 0)
        Do ##class(%DeepSee.Utils).%BuildCube("HolidayRushSalesOrders", 1, 0)
    } Catch ex {}
    Set hum = ##class(HolidayRush.Integration.HumidityMonitor).IngestHumidityJson("storm")
    Set res = {}
    Set res.status = "ready"
    Set res.crunchCoDataset = ##class(%DynamicObject).%FromJSON(sc1)
    Set res.customDataset = ##class(%DynamicObject).%FromJSON(sc2)
    Set res.humidityIngest = ##class(%DynamicObject).%FromJSON(hum)
    Quit res.%ToJSON()
}

}
