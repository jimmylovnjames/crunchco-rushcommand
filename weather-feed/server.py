#!/usr/bin/env python3
"""
External Weather Feed Microservice for CrunchCo RushCommand.
Fetches live hourly humidity, temperature, and dew point for CrunchCo's
Harrisburg, PA warehouse (40.264070, -76.795410) from Open-Meteo (free, no API key),
with automatic deterministic December 11, 2026 winter-storm fallback for offline use.
"""
import json
import math
import os
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer

LAT = float(os.environ.get("WAREHOUSE_LAT", "40.264070"))
LON = float(os.environ.get("WAREHOUSE_LON", "-76.795410"))
DEFAULT_MODE = os.environ.get("WEATHER_MODE", "live_with_fallback")
SNAPSHOT_DATE = os.environ.get("SNAPSHOT_DATE", "2026-12-11")


def calc_dew_point_c(temp_c: float, rh_pct: float) -> float:
    rh = max(1.0, min(100.0, rh_pct))
    a, b = 17.625, 243.04
    gamma = math.log(rh / 100.0) + (a * temp_c) / (b + temp_c)
    return round((b * gamma) / (a - gamma), 2)


def build_storm_profile(mode: str = "storm"):
    """Deterministic Harrisburg, PA winter-storm or dry-cold profile anchored to 2026-12-11."""
    base = datetime.strptime(SNAPSHOT_DATE + " 08:00:00", "%Y-%m-%d %H:%M:%S")
    hourly = []
    for h in range(48):
        ts = (base + timedelta(hours=h)).strftime("%Y-%m-%dT%H:00")
        if mode == "dry":
            rh = round(42.0 + 4.0 * math.sin(h / 6.0), 1)
            temp_c = round(-1.5 + 3.0 * math.sin((h - 4) / 8.0), 1)
            precip = 10
        else:
            # Approaching Mid-Atlantic winter damp front peaking overnight Dec 11-12
            wave = math.exp(-((h - 14) ** 2) / 90.0)
            rh = round(min(96.0, 62.0 + 26.0 * wave + 2.5 * math.sin(h / 3.0)), 1)
            temp_c = round(1.8 + 2.2 * wave - 1.5 * math.cos(h / 6.0), 1)
            precip = int(min(95, 25 + 65 * wave))
        hourly.append({
            "time": ts,
            "relative_humidity_2m": rh,
            "temperature_2m": temp_c,
            "dew_point_2m": calc_dew_point_c(temp_c, rh),
            "precipitation_probability": precip,
        })
    peak = max(hourly[:24], key=lambda x: x["relative_humidity_2m"])
    current = hourly[0]
    return {
        "location_id": "LOC-WARE-001",
        "location_name": "CrunchCo Distribution Center, Harrisburg, PA",
        "latitude": LAT,
        "longitude": LON,
        "source": f"deterministic-{mode}-feed",
        "fetched_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "current": current,
        "peak_24h": peak,
        "hourly": hourly,
    }


def fetch_open_meteo():
    url = (
        "https://api.open-meteo.com/v1/forecast"
        f"?latitude={LAT}&longitude={LON}"
        "&hourly=relative_humidity_2m,temperature_2m,dew_point_2m,precipitation_probability"
        "&forecast_days=2&timezone=America%2FNew_York"
    )
    req = urllib.request.Request(url, headers={"User-Agent": "CrunchCo-RushCommand/1.0"})
    with urllib.request.urlopen(req, timeout=4) as resp:
        raw = json.loads(resp.read().decode("utf-8"))
    h = raw.get("hourly", {})
    times = h.get("time", [])
    rhs = h.get("relative_humidity_2m", [])
    temps = h.get("temperature_2m", [])
    dews = h.get("dew_point_2m", [])
    precips = h.get("precipitation_probability", [])
    hourly = []
    for i in range(min(48, len(times))):
        rh = float(rhs[i])
        tc = float(temps[i])
        dp = float(dews[i]) if i < len(dews) and dews[i] is not None else calc_dew_point_c(tc, rh)
        pr = int(precips[i]) if i < len(precips) and precips[i] is not None else 0
        hourly.append({
            "time": times[i],
            "relative_humidity_2m": rh,
            "temperature_2m": tc,
            "dew_point_2m": dp,
            "precipitation_probability": pr,
        })
    if not hourly:
        raise ValueError("Empty Open-Meteo response")
    peak = max(hourly[:24], key=lambda x: x["relative_humidity_2m"])
    return {
        "location_id": "LOC-WARE-001",
        "location_name": "CrunchCo Distribution Center, Harrisburg, PA",
        "latitude": LAT,
        "longitude": LON,
        "source": "open-meteo-live",
        "fetched_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "current": hourly[0],
        "peak_24h": peak,
        "hourly": hourly,
    }


class WeatherHandler(BaseHTTPRequestHandler):
    def _send_json(self, code: int, payload: dict):
        body = json.dumps(payload, indent=2).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        qs = urllib.parse.parse_qs(parsed.query)
        mode = qs.get("mode", [DEFAULT_MODE])[0]

        if parsed.path == "/health":
            return self._send_json(200, {"status": "ok", "service": "crunchco-weather-feed", "mode": DEFAULT_MODE})

        if parsed.path in ("/weather/harrisburg", "/weather"):
            if mode in ("storm", "dry"):
                return self._send_json(200, build_storm_profile(mode))
            try:
                return self._send_json(200, fetch_open_meteo())
            except Exception as exc:
                fallback = build_storm_profile("storm")
                fallback["fallback_reason"] = str(exc)
                return self._send_json(200, fallback)

        return self._send_json(404, {"error": "Not found", "endpoints": ["/health", "/weather/harrisburg"]})

    def log_message(self, fmt, *args):
        print(f"[weather-feed] {self.address_string()} - {fmt % args}", flush=True)


if __name__ == "__main__":
    port = int(os.environ.get("PORT", "8085"))
    print(f"[weather-feed] Listening on 0.0.0.0:{port} (mode={DEFAULT_MODE})", flush=True)
    HTTPServer(("0.0.0.0", port), WeatherHandler).serve_forever()
