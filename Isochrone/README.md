# Pillar 2: Dynamic Tactical Isochrone & Convergence Engine
**Kochi City Police Commissionerate (Ernakulam, Kerala)** — B.Tech CSE Capstone Prototype

A standalone, real-time full-stack geospatial convergence engine built with **FastAPI + PostGIS + Valhalla (optional OSRM) + React/Tailwind/Leaflet**, exposing versioned REST (`/api/v1`) and WebSocket (`/ws/v1`) contracts for seamless integration with the **Flutter mobile app** (`flutter_map`, `local_auth`, Android Keystore ECC P-256).

---

## Architecture & Module Layout

```text
backend/
  app/
    main.py                # FastAPI factory, lifespan migrations, background loops, /health
    config.py              # Pydantic settings loaded from env / .env
    db.py                  # AsyncPG engine, idempotent SQL migration runner, PostGIS helpers
    runtime.py             # Coordinates routing, traffic, state machine, storage & WebSockets
    storage.py             # PostGIS repository & in-memory repository (for tests / DB-free dev)
    valhalla_client.py     # Valhalla /route, /sources_to_targets, and reverse /isochrone (auto & pedestrian)
    osrm_client.py         # Optional OSRM /route and /table client (car & foot)
    isochrone_builder.py   # Network-constrained reverse travel-time polygons (Goshree, Venduruthy, Mattancherry) + Euclidean baseline
    traffic_poller.py      # TomTom v4 (primary live) & optional HERE v7 + SIMULATED presets (KOCHI_PEAK, KOCHI_OFF_PEAK, BRIDGE_LOCKDOWN)
    eta_engine.py          # Graph-weighted ETAs, corridor congestion multipliers & rerouting hysteresis
    state_machine.py       # ASSIGNED → ACKNOWLEDGED → EN_ROUTE → INSIDE_ISOCHRONE → ARRIVED, STRAGGLER/OFFLINE, ECC P-256 nonces
    visibility_filter.py   # Server-side chain-of-command scoping (~75m quantized peers for CPO/SCPO/ASI; exact view for SI/CI/ACP/DCP/Admin)
    ws_manager.py          # Topic pub/sub WebSockets (op:{op_id}, zone:{zone_id}, unit:{unit_id})
    simulator.py           # Real-time multi-unit GPS movement simulator, straggler injection & manual override
    routers/               # REST & WebSocket routers (operations, units, traffic, simulator, ws)
  migrations/
    001_init_postgis.sql   # PostGIS schema (zones, units, positions, operations, operation_units)
    002_seed_kochi.sql     # Seeds 5 Kochi Police zones & 14 units (unit-fk-01..unit-kl-13, unit-cmd-00)
  tests/                   # Standalone pytest suite (in-memory repo, no containers required)
frontend/
  src/
    pages/AdminDashboard.jsx   # Command dashboard (/admin)
    pages/OfficerTactical.jsx  # Officer tactical view, Use My GPS, Mock TEE arrival (/officer)
    components/TacticalMap.jsx # Leaflet tactical map & Euclidean comparison overlay
    api/client.js              # REST/WS client & WebCrypto ECDSA P-256 Mock TEE helper
scripts/
  setup_osm.sh             # Downloads Geofabrik southern-zone PBF & crops to Kochi bbox
  start.sh                 # Clean staged startup (PostGIS + Valhalla → Backend + Frontend)
  stop.sh                  # Stops stack (with optional DB volume wipe)
  _compose.sh              # Auto-detects podman-compose / docker compose / podman compose
data/                      # Git-ignored runtime OSM extracts & Valhalla/OSRM graph tiles
```

---

## Prerequisites

- **Container runtime:** Podman (with `podman-compose`) or Docker (with `docker compose`)
- **Utilities:** `curl`, `bash`
- **Optional OSM crop tool:** `osmium` (`osmium-tool`), `osmconvert`, or Python `pyosmium` (`pip install osmium`) to crop the ~560 MB Southern India extract down to the ~11 MB Kochi/Ernakulam extract
- **For local tests / host development:** Python `>= 3.11` and Node.js `>= 20` (`npm`)
- **Network & disk (first-time setup only):** Internet access to download Geofabrik `southern-zone-latest.osm.pbf` (~560 MB) and space for generated Valhalla tiles

---

## First-Time Setup

### 1. Create Environment Configuration
```bash
cp .env.example .env
```
By default, `.env.example` runs in offline `TRAFFIC_MODE=SIMULATED`. To use live traffic flow data, set `TOMTOM_API_KEY` with `TRAFFIC_MODE=LIVE_TOMTOM` (or `HERE_API_KEY` with `TRAFFIC_MODE=LIVE_HERE`).

*(Note: `scripts/start.sh` will also copy `.env.example` to `.env` automatically if `.env` does not exist.)*

### 2. Set Up the Backend Python Virtual Environment
Used for running `pytest`, optional `pyosmium` cropping, local Uvicorn development, and (optionally) `podman-compose`:
```bash
python3 -m venv backend/.venv
backend/.venv/bin/pip install -r backend/requirements.txt

# Optional: if using Podman without a system-wide podman-compose binary
backend/.venv/bin/pip install podman-compose

# Optional: if neither `osmium` nor `osmconvert` is installed on your OS
backend/.venv/bin/pip install osmium
```

### 3. Download & Crop Kochi OSM Data
```bash
./scripts/setup_osm.sh
```
This script:
1. Downloads Geofabrik `southern-zone-latest.osm.pbf` into `data/osm/` (skips if already present).
2. Crops it to the Kochi/Ernakulam bounding box `76.15,9.85,76.45,10.15` (override via `KOCHI_OSM_BBOX`) using `osmium`, `osmconvert`, or `pyosmium` (falls back to the full PBF with a warning if none are installed).
3. Stages `data/valhalla/kochi.osm.pbf` for the Valhalla container.

Optional environment overrides for `setup_osm.sh`:
- `KOCHI_OSM_BBOX=min_lon,min_lat,max_lon,max_lat` — custom crop bounding box
- `OSM_EXTRACT_URL=...` — alternate PBF extract URL
- `PREPARE_OSRM=1 ./scripts/setup_osm.sh` — also builds OSRM `car` and `foot` MLD graphs in `data/osrm/` (uses `CONTAINER_RUNTIME` if set, otherwise `podman` or `docker`)

*(If you skip this step, `./scripts/start.sh` runs `setup_osm.sh` automatically when `data/valhalla/` has neither `kochi.osm.pbf` nor `valhalla_tiles.tar`.)*

---

## Running the Project

### Recommended: Full Stack via Helper Scripts (`start.sh` / `stop.sh`)
The scripts automatically resolve the compose tool in order: `backend/.venv/bin/podman-compose` → `podman-compose` → `docker compose` → `podman compose`.

```bash
./scripts/start.sh           # Clean start (PostGIS + Valhalla → wait → Backend + Frontend)
./scripts/start.sh --build   # Rebuild backend/frontend container images before starting
./scripts/start.sh --fresh   # Wipe postgis_data volume for a fresh DB seed (keeps Valhalla tiles; alias: --reset-db)

./scripts/stop.sh            # Stop & remove containers and network (keeps DB volume & Valhalla tiles)
./scripts/stop.sh --clean    # Also wipe postgis_data volume (keeps Valhalla tiles; aliases: -v, --volumes)
```

> **First Valhalla startup:** The first time Valhalla starts with a fresh `data/valhalla/kochi.osm.pbf`, it builds `valhalla_tiles.tar`, `admin_data/admins.sqlite`, and `timezone_data/timezones.sqlite`. Subsequent starts reuse these cached files and come up in seconds.
>
> **Database seeding:** On startup, the backend idempotently executes `backend/migrations/*.sql`, creating the PostGIS schema and seeding **5 Kochi Police zones** (`ZONE-WEST`, `ZONE-CENTRAL`, `ZONE-ISLANDS`, `ZONE-EAST`, `ZONE-NORTH`) and **14 units** (`unit-fk-01` through `unit-kl-13`, plus `unit-cmd-00`).

### Alternative: Direct Compose
```bash
docker compose up -d --build
# or with Podman:
./backend/.venv/bin/podman-compose up -d --build
```

### Optional: Use OSRM Instead of Valhalla
1. Build OSRM graphs: `PREPARE_OSRM=1 ./scripts/setup_osm.sh`
2. Set `ROUTING_ENGINE=osrm` in `.env`
3. Start with the `osrm` profile:
   ```bash
   docker compose --profile osrm up -d
   ```
   *(OSRM car listens on `localhost:5000`; OSRM foot listens on `localhost:5001`.)*

### Alternative: Run Backend & Frontend on the Host
Keep PostGIS and Valhalla in containers, then run Uvicorn and Vite locally:
```bash
docker compose up -d postgis valhalla
# or: ./backend/.venv/bin/podman-compose up -d postgis valhalla

# Terminal 1 — Backend
cd backend
DATABASE_URL="postgresql+asyncpg://kochi_police:kochi_tactical_secret@localhost:5432/kochi_isochrone" \
VALHALLA_URL="http://localhost:8002" \
.venv/bin/uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload

# Terminal 2 — Frontend
cd frontend
npm install   # first time only
npm run dev
```

For quick backend-only development without PostGIS, pass `USE_IN_MEMORY_STORE=1` when launching Uvicorn.

---

## Service URLs

| Service | URL / Address |
| --- | --- |
| **Admin Command UI** | http://localhost:5173/admin |
| **Officer Tactical UI** | http://localhost:5173/officer?unit_id=unit-fk-01 |
| **FastAPI OpenAPI Docs** | http://localhost:8000/docs |
| **Backend Health Check** | http://localhost:8000/health |
| **Valhalla Routing Engine** | http://localhost:8002/status |
| **PostGIS** | `localhost:5432` (db: `kochi_isochrone`, user: `kochi_police`) |
| **OSRM Car / Foot (optional)** | `http://localhost:5000` / `http://localhost:5001` |

---

## Configuration Reference (`.env`)

| Variable | Default | Purpose |
| --- | --- | --- |
| `POSTGRES_DB` / `POSTGRES_USER` / `POSTGRES_PASSWORD` | `kochi_isochrone` / `kochi_police` / `kochi_tactical_secret` | PostGIS container credentials |
| `DATABASE_URL` | `postgresql+asyncpg://kochi_police:kochi_tactical_secret@postgis:5432/kochi_isochrone` | Async SQLAlchemy DB URL |
| `ROUTING_ENGINE` | `valhalla` | Routing backend: `valhalla` or `osrm` |
| `VALHALLA_URL` | `http://valhalla:8002` | Valhalla endpoint |
| `OSRM_CAR_URL` / `OSRM_FOOT_URL` | `http://osrm-car:5000` / `http://osrm-foot:5000` | Optional OSRM endpoints |
| `TRAFFIC_MODE` | `SIMULATED` | `SIMULATED`, `LIVE_TOMTOM`, or `LIVE_HERE` |
| `TOMTOM_API_KEY` / `HERE_API_KEY` | *(empty)* | Live traffic provider API keys |
| `TRAFFIC_POLL_INTERVAL_S` | `60` | Live traffic poll interval (seconds) |
| `TELEMETRY_INTERVAL_S` | `5` | Simulator / telemetry tick interval (seconds) |
| `ISOCHRONE_RECOMPUTE_INTERVAL_S` | `30` | Background convergence recompute cadence (seconds) |
| `VITE_API_BASE_URL` | `http://localhost:8000` | Backend REST origin for Vite frontend |
| `VITE_WS_BASE_URL` | `ws://localhost:8000` | Backend WebSocket origin for Vite frontend |

Additional thresholds defined in `.env.example` and `backend/app/config.py` (used directly when running on the host, or add them under `backend.environment` in `docker-compose.yml` to override inside containers):
- `TRAFFIC_BBOX` (`76.22,9.90,76.36,10.05`)
- `OFFLINE_HEARTBEAT_TIMEOUT_S` (`60`)
- `ARRIVAL_GEOFENCE_RADIUS_M` (`50.0`), `NONCE_TTL_SECONDS` (`120`)
- `REROUTE_DEVIATION_M` (`50.0`), `REROUTE_CONSECUTIVE_FIXES` (`3`), `REROUTE_MIN_SAVINGS_S` (`120.0`), `REROUTE_MIN_SAVINGS_PCT` (`0.10`)
- `EMERGENCY_SIREN_FACTOR` (`1.25`)
- `KOCHI_OSM_BBOX` (`76.15,9.85,76.45,10.15`)

---

## Live GPS, Simulator & UI Testing

1. **Admin Command UI (`http://localhost:5173/admin`):**
   - Click on the map to place/relocate the rendezvous target and create or update convergence operations.
   - Toggle **Euclidean Circle** to compare naive straight-line radius vs. Valhalla's network-constrained reverse isochrone.
   - Switch traffic presets (`KOCHI_PEAK`, `KOCHI_OFF_PEAK`, `BRIDGE_LOCKDOWN`), override corridor congestion (`goshree_bridges`, `venduruthy_bridge`, `mg_road`, `vyttila_junction`, `edappally_toll`), and start/stop the fleet simulator or inject stragglers per unit.

2. **Officer Web UI (`http://localhost:5173/officer?unit_id=unit-fk-01`):**
   - Click **`Use My GPS`** in the Drive Mode panel to stream browser geolocation (`source: "BROWSER_GPS"`) to `POST /api/v1/units/telemetry` and pause simulator `auto_drive` for that unit.
   - Use manual joystick controls or acknowledge, accept reroutes, and test arrival confirmation inside the 50m geofence using WebCrypto ECDSA P-256 (with automatic fallback to server Mock TEE).
   - *Note:* Browsers require `http://localhost:5173` or HTTPS for `navigator.geolocation`. Valhalla tiles cover Kochi (`[76.15, 9.85, 76.45, 10.15]`); if testing from outside Kochi, use browser DevTools → Sensors to spoof a Kochi coordinate.

3. **Flutter Mobile App / External Client:**
   - Send fixes every 5–10s via `POST http://localhost:8000/api/v1/units/telemetry` (`unit_id`, `lat`, `lon`, `speed_kmh`, `source`, `siren_active`), or stream JSON frames over `ws://localhost:8000/ws/v1/units/{unit_id}`:
     ```json
     {"type": "telemetry", "lat": 9.9742, "lon": 76.2815, "speed_kmh": 32.0, "source": "FLUTTER_GPS", "siren_active": true}
     ```

---

## Key REST & WebSocket Contracts

| Endpoint / Topic | Purpose |
| --- | --- |
| `GET /health` | Health status, active routing engine, traffic mode & connected WS unit count |
| `GET /api/v1/zones` | List seeded Kochi Police jurisdiction zones |
| `GET /api/v1/units` | List all seeded units with latest positions |
| `POST /api/v1/units/telemetry` | Ingest GPS telemetry frame (5–10s cadence) |
| `GET /api/v1/units/{unit_id}/tactical-view` | Officer tactical payload with server-filtered ~75m quantized peers |
| `POST /api/v1/units/{unit_id}/register-key` | Register Android Keystore ECC P-256 public key (SPKI PEM) |
| `GET /api/v1/operations` / `POST /api/v1/operations` | List operations / create convergence operation & compute reverse isochrone |
| `GET /api/v1/operations/{op_id}` | Get operation state (supports `viewer_rank` & `viewer_zone_id` filtering) |
| `PUT /api/v1/operations/{op_id}/relocate` | Relocate rendezvous target/deadline & recalculate isochrone + ETAs |
| `POST /api/v1/operations/{op_id}/recalculate` | Force live recalculation of isochrone and ETAs |
| `POST /api/v1/operations/{op_id}/units/{unit_id}/acknowledge` | Transition `ASSIGNED → ACKNOWLEDGED` |
| `POST /api/v1/operations/{op_id}/units/{unit_id}/accept-reroute` | Accept hysteresis-validated reroute suggestion |
| `POST /api/v1/operations/{op_id}/units/{unit_id}/arrival-challenge` | Request single-use nonce & check 50m arrival geofence |
| `POST /api/v1/operations/{op_id}/units/{unit_id}/mock-tee-sign` | Server-side Mock TEE ECDSA P-256 signer (for web testing) |
| `POST /api/v1/operations/{op_id}/units/{unit_id}/arrive` | Verify 50m geofence + ECDSA P-256 signature (`ARRIVED`) |
| `GET /api/v1/traffic` / `POST /api/v1/traffic/mode` | Inspect or switch traffic mode (`SIMULATED`, `LIVE_TOMTOM`, `LIVE_HERE`) & preset |
| `POST /api/v1/traffic/corridor` / `POST /api/v1/traffic/reset` | Override corridor congestion factor or clear overrides |
| `GET /api/v1/simulator` / `POST /api/v1/simulator/control` | Inspect or control simulator (`start`, `stop`, `move_unit`, `set_auto_drive`, `inject_straggler`, `clear_straggler`) |
| `WS /ws/v1/operations/{op_id}` | Live operation snapshot, isochrone & telemetry updates |
| `WS /ws/v1/zones/{zone_id}` | Zone-scoped broadcast stream |
| `WS /ws/v1/units/{unit_id}` | Unit presence tracking & bidirectional telemetry |

---

## Running Automated Tests (`pytest`)

The test suite runs standalone using the in-memory repository (`use_memory_repo=True`, background loops disabled) — running containers are **not** required:

```bash
cd backend
.venv/bin/pytest -v
```

Test modules:
- `test_isochrone_st_within.py` — `ST_Within` isochrone containment & Kochi bridge/water constraints
- `test_eta_and_straggler.py` — ETA weighting, straggler/offline flagging & rerouting hysteresis
- `test_visibility_filter.py` — server-side chain-of-command & ~75m peer quantization
- `test_nonce_arrival.py` — single-use ECC P-256 nonce-gated arrival (ASN.1 DER & WebCrypto raw P1363 signatures)
- `test_api_integration.py` — end-to-end REST API integration flow

---

## Troubleshooting

- **`ERROR: No compose tool found`:** Install `docker compose`, system `podman-compose`, or run `backend/.venv/bin/pip install podman-compose`.
- **Valhalla readiness timeout on first start:** Tile generation from `data/valhalla/kochi.osm.pbf` runs once and can take longer on slower disks/CPUs. Check logs with `podman logs -f kochi-valhalla` (or `docker logs -f kochi-valhalla`), then re-run `./scripts/start.sh`.
- **Reset database without rebuilding map tiles:** Run `./scripts/start.sh --fresh` (or `./scripts/stop.sh --clean`). Only `postgis_data` is wiped; `data/valhalla/` is preserved.
- **Live traffic key missing or unreachable:** If `TOMTOM_API_KEY` or `HERE_API_KEY` is unset, switch `TRAFFIC_MODE=SIMULATED` in `.env` or via `POST /api/v1/traffic/mode`.
- **Routing fails for browser GPS coordinates outside Kochi:** The cropped graph covers `[76.15, 9.85, 76.45, 10.15]`. Spoof a Kochi location in browser DevTools → Sensors when testing remotely.
