#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Clean Stop Script for Kochi Isochrone & Convergence Engine
# Usage:
#   ./scripts/stop.sh          # Stop and remove containers & network (keeps DB & Valhalla tiles)
#   ./scripts/stop.sh --clean  # Also remove postgis_data volume (fresh DB on next start)
# ==============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

# shellcheck source=scripts/_compose.sh
source "${ROOT_DIR}/scripts/_compose.sh"
resolve_compose_cmd "${ROOT_DIR}"

CLEAN_VOLUMES=0
for arg in "$@"; do
  case "${arg}" in
    --clean|-v|--volumes)
      CLEAN_VOLUMES=1
      ;;
    -h|--help)
      echo "Usage: $0 [--clean|-v|--volumes]"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      echo "Usage: $0 [--clean|-v|--volumes]" >&2
      exit 1
      ;;
  esac
done

echo "Stopping Kochi Isochrone stack..."
compose_down "${CLEAN_VOLUMES}"
if [[ "${CLEAN_VOLUMES}" == "1" ]]; then
  echo "Stopped containers and removed postgis_data volume (Valhalla tiles in data/valhalla/ preserved)."
else
  echo "Stopped containers (postgis_data volume and data/valhalla/ tiles preserved)."
fi
