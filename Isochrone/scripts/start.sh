#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Clean Start Script for Kochi Isochrone & Convergence Engine (with Valhalla)
# Usage:
#   ./scripts/start.sh           # Stop any stale stack & start fresh
#   ./scripts/start.sh --build   # Rebuild backend/frontend images before starting
#   ./scripts/start.sh --fresh   # Also wipe local volumes (e.g., if using local-db profile)
# ==============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

# shellcheck source=scripts/_compose.sh
source "${ROOT_DIR}/scripts/_compose.sh"
resolve_compose_cmd "${ROOT_DIR}"

BUILD_FLAG=""
RESET_DB=0
for arg in "$@"; do
  case "${arg}" in
    --build)
      BUILD_FLAG="--build"
      ;;
    --fresh|--reset-db)
      RESET_DB=1
      ;;
    -h|--help)
      echo "Usage: $0 [--build] [--fresh|--reset-db]"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      echo "Usage: $0 [--build] [--fresh|--reset-db]" >&2
      exit 1
      ;;
  esac
done

if [[ ! -f "${ROOT_DIR}/.env" && -f "${ROOT_DIR}/.env.example" ]]; then
  echo "Creating .env from .env.example..."
  cp "${ROOT_DIR}/.env.example" "${ROOT_DIR}/.env"
fi

if ! grep -Eq '^DATABASE_URL=.+' "${ROOT_DIR}/.env"; then
  echo "ERROR: DATABASE_URL is not set in ${ROOT_DIR}/.env (e.g., your Supabase Postgres URI)." >&2
  exit 1
fi

if [[ ! -f "${ROOT_DIR}/data/valhalla/kochi.osm.pbf" && ! -f "${ROOT_DIR}/data/valhalla/valhalla_tiles.tar" ]]; then
  echo "Valhalla OSM/tile data not found in data/valhalla/. Running ./scripts/setup_osm.sh..."
  "${ROOT_DIR}/scripts/setup_osm.sh"
fi

echo "[1/4] Stopping any previous project containers for a clean start..."
if [[ "${RESET_DB}" == "1" ]]; then
  echo "      (--fresh enabled: wiping postgis_data volume; Valhalla tiles in data/valhalla are preserved)"
fi
compose_down "${RESET_DB}" >/dev/null 2>&1 || true

echo "[2/4] Starting Valhalla (using external DATABASE_URL from .env)..."
"${COMPOSE_CMD[@]}" up -d valhalla

wait_for_url() {
  local name="$1"
  local url="$2"
  local max_attempts="$3"
  local attempt=1
  while (( attempt <= max_attempts )); do
    if curl -sf "${url}" >/dev/null 2>&1; then
      echo "      ${name} is ready (${url})."
      return 0
    fi
    sleep 2
    ((attempt++))
  done
  echo "ERROR: ${name} did not become ready at ${url} within $((max_attempts * 2))s." >&2
  return 1
}

echo "[3/4] Waiting for Valhalla routing engine (http://localhost:8002/status)..."
wait_for_url "Valhalla" "http://localhost:8002/status" 60

echo "[4/4] Starting Backend and Frontend..."
if [[ -n "${BUILD_FLAG}" ]]; then
  "${COMPOSE_CMD[@]}" up -d --build backend frontend
else
  "${COMPOSE_CMD[@]}" up -d backend frontend
fi

wait_for_url "Backend API" "http://localhost:8000/health" 45
wait_for_url "Frontend UI" "http://localhost:5173" 30

echo ""
echo "All services are running:"
echo "  - Admin Command UI : http://localhost:5173/admin"
echo "  - Officer UI       : http://localhost:5173/officer?unit_id=unit-fk-01"
echo "  - Backend Health   : http://localhost:8000/health"
echo "  - FastAPI Docs     : http://localhost:8000/docs"
echo "  - Valhalla Status  : http://localhost:8002/status"
echo "  - Database         : External PostgreSQL/PostGIS (DATABASE_URL in .env)"
