#!/usr/bin/env bash
# One-command setup for CrunchCo RushCommand on InterSystems SCO Community Edition
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

DATASET_COMMIT="90f15b90705043aab2cd79092db925acc3604a62"
DATASET_BASE="https://raw.githubusercontent.com/isc-chlangle/sc-developer-contest-setup/${DATASET_COMMIT}/dataset"

CSV_FILES=(
  BOM.csv
  carriers.csv
  customers.csv
  demandPlan.csv
  inventoryThresholds.csv
  locations.csv
  productInventory.csv
  products.csv
  purchaseOrderLines.csv
  purchaseOrders.csv
  salesOrderLines.csv
  salesOrders.csv
  salesShipmentLines.csv
  salesShipments.csv
  suppliers.csv
  supplyShipmentLines.csv
  supplyShipments.csv
)

command -v docker >/dev/null 2>&1 || { echo "Error: Docker is required."; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "Error: Python 3 is required."; exit 1; }

echo "==> 1. Preparing durable directories"
mkdir -p external/dur webgateway/durable dataset custom-dataset
if [ "$(uname -s)" = "Linux" ]; then
  if [ "$(id -u)" = "0" ]; then
    chown -R 51773:51773 external webgateway/durable
  else
    chmod -R a+rwx external webgateway/durable 2>/dev/null || true
    echo "    Note: On Linux, if SCO fails to write to ./external/dur, run: sudo chown -R 51773:51773 external"
  fi
fi

echo "==> 2. Downloading official CrunchCo contest dataset (pinned commit ${DATASET_COMMIT:0:7})"
for f in "${CSV_FILES[@]}"; do
  if [ ! -s "dataset/$f" ]; then
    curl -fsSL "${DATASET_BASE}/$f" -o "dataset/$f"
  fi
done

echo "==> 3. Generating custom Warehouse Microclimate & Zone extension dataset"
python3 scripts/generate_zone_dataset.py dataset custom-dataset

echo "==> 4. Building and starting SCO Community Edition + WebGateway + Weather Feed"
docker compose up -d --build

echo "==> 5. Waiting for /api/rushcommand/health on http://localhost:52773"
for i in $(seq 1 60); do
  if curl -fsS http://localhost:52773/api/rushcommand/health >/dev/null 2>&1; then
    echo "    SCO REST API is up!"
    break
  fi
  sleep 3
done

echo "==> 6. Bootstrapping CrunchCo + custom dataset, cubes, KPIs, and humidity alerts"
curl -fsS -X POST http://localhost:52773/api/rushcommand/setup/bootstrap | python3 -m json.tool

echo ""
echo "============================================================"
echo " CrunchCo RushCommand is READY!"
echo " Dashboard : http://localhost:52773/api/rushcommand/"
echo " OpenAPI   : http://localhost:52773/api/rushcommand/openapi.json"
echo " SCO Portal: http://localhost:52773/csp/sys/%25CSP.Portal.Home.zen?\$NAMESPACE=SC"
echo " Run tests : python3 tests/test_api.py --base-url http://localhost:52773/api/rushcommand"
echo "============================================================"
