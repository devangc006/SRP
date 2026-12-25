#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Kochi OSM PBF Download, Crop & Routing Graph Preparation Script
# Downloads Geofabrik kerala-latest.osm.pbf, crops to Kochi/Ernakulam bbox
# [76.15, 9.85, 76.45, 10.15] if osmium/pyosmium/osmconvert is installed,
# and places the extract into ./data/valhalla/ (and optionally ./data/osrm/).
# ==============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OSM_DIR="${ROOT_DIR}/data/osm"
VALHALLA_DIR="${ROOT_DIR}/data/valhalla"
OSRM_CAR_DIR="${ROOT_DIR}/data/osrm/car"
OSRM_FOOT_DIR="${ROOT_DIR}/data/osrm/foot"

BBOX="${KOCHI_OSM_BBOX:-76.15,9.85,76.45,10.15}"
KERALA_URL="${OSM_EXTRACT_URL:-https://download.geofabrik.de/asia/india/southern-zone-latest.osm.pbf}"
KERALA_PBF="${OSM_DIR}/southern-zone-latest.osm.pbf"
KOCHI_PBF="${OSM_DIR}/kochi-ernakulam.osm.pbf"

mkdir -p "${OSM_DIR}" "${VALHALLA_DIR}" "${OSRM_CAR_DIR}" "${OSRM_FOOT_DIR}"

echo "[1/3] Checking Kerala OSM PBF at ${KERALA_PBF}..."
if [[ ! -f "${KERALA_PBF}" ]]; then
  echo "Downloading ${KERALA_URL}..."
  curl -fL --progress-bar "${KERALA_URL}" -o "${KERALA_PBF}"
else
  echo "Found existing ${KERALA_PBF}, skipping download."
fi

PY_OSMIUM=""
if python3 -c "import osmium" >/dev/null 2>&1; then
  PY_OSMIUM="python3"
elif [[ -x "${ROOT_DIR}/backend/.venv/bin/python3" ]] && "${ROOT_DIR}/backend/.venv/bin/python3" -c "import osmium" >/dev/null 2>&1; then
  PY_OSMIUM="${ROOT_DIR}/backend/.venv/bin/python3"
fi

echo "[2/3] Cropping to Kochi/Ernakulam bbox (${BBOX})..."
TARGET_PBF="${KERALA_PBF}"
if command -v osmium >/dev/null 2>&1; then
  osmium extract --bbox "${BBOX}" --strategy complete_ways --overwrite "${KERALA_PBF}" -o "${KOCHI_PBF}"
  TARGET_PBF="${KOCHI_PBF}"
  echo "Cropped with osmium -> ${KOCHI_PBF}"
elif command -v osmconvert >/dev/null 2>&1; then
  osmconvert "${KERALA_PBF}" -b="${BBOX}" --complete-ways -o="${KOCHI_PBF}"
  TARGET_PBF="${KOCHI_PBF}"
  echo "Cropped with osmconvert -> ${KOCHI_PBF}"
elif [[ -n "${PY_OSMIUM}" ]]; then
  echo "Using pyosmium (${PY_OSMIUM}) two-pass complete-ways crop..."
  "${PY_OSMIUM}" - "${KERALA_PBF}" "${KOCHI_PBF}" "${BBOX}" <<'PY'
import sys, osmium

src, dst, bbox_str = sys.argv[1], sys.argv[2], sys.argv[3]
min_lon, min_lat, max_lon, max_lat = [float(x) for x in bbox_str.split(",")]

class Pass1(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.bbox_nodes = set()
        self.keep_nodes = set()
        self.keep_ways = set()

    def node(self, n):
        if n.location.valid() and min_lon <= n.location.lon <= max_lon and min_lat <= n.location.lat <= max_lat:
            self.bbox_nodes.add(n.id)
            self.keep_nodes.add(n.id)

    def way(self, w):
        if any(nd.ref in self.bbox_nodes for nd in w.nodes):
            self.keep_ways.add(w.id)
            for nd in w.nodes:
                self.keep_nodes.add(nd.ref)

p1 = Pass1()
p1.apply_file(src, locations=False)

class Pass2(osmium.SimpleHandler):
    def __init__(self, writer):
        super().__init__()
        self.writer = writer

    def node(self, n):
        if n.id in p1.keep_nodes:
            self.writer.add_node(n)

    def way(self, w):
        if w.id in p1.keep_ways:
            self.writer.add_way(w)

    def relation(self, r):
        if any(
            (m.type == "n" and m.ref in p1.keep_nodes) or (m.type == "w" and m.ref in p1.keep_ways)
            for m in r.members
        ):
            self.writer.add_relation(r)

writer = osmium.SimpleWriter(dst, overwrite=True)
Pass2(writer).apply_file(src, locations=False)
writer.close()
PY
  TARGET_PBF="${KOCHI_PBF}"
  echo "Cropped with pyosmium -> ${KOCHI_PBF}"
else
  echo "WARNING: Neither osmium, osmconvert, nor pyosmium found. Falling back to full kerala-latest.osm.pbf."
fi

echo "[3/3] Staging PBF for Valhalla (and optional OSRM)..."
cp -f "${TARGET_PBF}" "${VALHALLA_DIR}/kochi.osm.pbf"
echo "Staged ${VALHALLA_DIR}/kochi.osm.pbf for Valhalla container."

if [[ "${PREPARE_OSRM:-0}" == "1" ]]; then
  CONTAINER_CMD="${CONTAINER_RUNTIME:-$(command -v podman || command -v docker || true)}"
  if [[ -n "${CONTAINER_CMD}" ]]; then
    echo "Building optional OSRM car & foot MLD graphs using ${CONTAINER_CMD}..."
    cp -f "${TARGET_PBF}" "${OSRM_CAR_DIR}/kochi.osm.pbf"
    cp -f "${TARGET_PBF}" "${OSRM_FOOT_DIR}/kochi.osm.pbf"

    ${CONTAINER_CMD} run --rm -v "${OSRM_CAR_DIR}:/data:Z" docker.io/osrm/osrm-backend:latest \
      osrm-extract -p /opt/car.lua /data/kochi.osm.pbf
    ${CONTAINER_CMD} run --rm -v "${OSRM_CAR_DIR}:/data:Z" docker.io/osrm/osrm-backend:latest \
      osrm-partition /data/kochi.osrm
    ${CONTAINER_CMD} run --rm -v "${OSRM_CAR_DIR}:/data:Z" docker.io/osrm/osrm-backend:latest \
      osrm-customize /data/kochi.osrm

    ${CONTAINER_CMD} run --rm -v "${OSRM_FOOT_DIR}:/data:Z" docker.io/osrm/osrm-backend:latest \
      osrm-extract -p /opt/foot.lua /data/kochi.osm.pbf
    ${CONTAINER_CMD} run --rm -v "${OSRM_FOOT_DIR}:/data:Z" docker.io/osrm/osrm-backend:latest \
      osrm-partition /data/kochi.osrm
    ${CONTAINER_CMD} run --rm -v "${OSRM_FOOT_DIR}:/data:Z" docker.io/osrm/osrm-backend:latest \
      osrm-customize /data/kochi.osrm
    echo "OSRM car & foot graphs prepared."
  else
    echo "WARNING: PREPARE_OSRM=1 set but neither podman nor docker found."
  fi
fi

echo "Done! Start services with: podman compose up -d (or docker compose up -d)"
