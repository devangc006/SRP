import React, { useMemo } from "react";
import {
  Circle,
  CircleMarker,
  GeoJSON,
  MapContainer,
  Polyline,
  Popup,
  TileLayer,
  Tooltip,
  useMapEvents,
} from "react-leaflet";
import { formatAge, formatEta, getStatusColor } from "./StatusBadge";

const KOCHI_CENTER = [9.974, 76.282];

function geojsonKey(prefix, geojson) {
  if (!geojson) return `${prefix}-empty`;
  if (geojson.type === "FeatureCollection") {
    const feats = geojson.features || [];
    const sig = feats
      .map((f) => `${f.properties?.id || ""}:${f.properties?.covered ? 1 : 0}`)
      .join(",");
    return `${prefix}-fc-${feats.length}-${sig}`;
  }
  if (geojson.type === "MultiPolygon") {
    const polys = geojson.coordinates || [];
    return `${prefix}-mp-${polys.length}-${JSON.stringify(polys[0]?.[0]?.[0] || [])}`;
  }
  const coords = geojson?.coordinates;
  if (!Array.isArray(coords) || coords.length === 0) return `${prefix}-empty`;
  const ring = Array.isArray(coords[0]?.[0]) ? coords[0] : coords;
  if (!Array.isArray(ring) || ring.length === 0) return `${prefix}-0`;
  const first = ring[0];
  const mid = ring[Math.floor(ring.length / 2)];
  const last = ring[ring.length - 1];
  return `${prefix}-${ring.length}-${first?.[0]}-${first?.[1]}-${mid?.[0]}-${mid?.[1]}-${last?.[0]}-${last?.[1]}`;
}

function getDutyColor(dutyStatus) {
  switch (String(dutyStatus || "").toUpperCase()) {
    case "RESERVE":
      return "#06B6D4";
    case "ON_OPERATION":
      return "#F59E0B";
    case "OFF_DUTY":
      return "#64748B";
    default:
      return "#10B981";
  }
}

function MapClickHandler({ onMapClick }) {
  useMapEvents({
    click(e) {
      if (onMapClick) {
        onMapClick(e.latlng.lat, e.latlng.lng);
      }
    },
  });
  return null;
}

export const TacticalMap = React.memo(function TacticalMap({
  destLat,
  destLon,
  isochroneGeojson,
  euclideanGeojson,
  showEuclidean = false,
  beatsGeojson = null,
  showBeats = true,
  coverageVacuumGeojson = null,
  showVacuum = true,
  highlightVacuum = false,
  units = [],
  onMapClick,
  geofenceRadiusM = 50,
  heightClass = "h-[580px]",
  centerOverride = null,
  zoom = 12,
  showLegend = true,
}) {
  const hasValidDest = Number.isFinite(destLat) && Number.isFinite(destLon);
  const center = centerOverride || (hasValidDest ? [destLat, destLon] : KOCHI_CENTER);
  const isoKey = useMemo(() => geojsonKey("iso", isochroneGeojson), [isochroneGeojson]);
  const eucKey = useMemo(() => geojsonKey("euc", euclideanGeojson), [euclideanGeojson]);
  const beatKey = useMemo(() => geojsonKey("beats", beatsGeojson), [beatsGeojson]);
  const vacKey = useMemo(() => geojsonKey("vac", coverageVacuumGeojson), [coverageVacuumGeojson]);

  return (
    <div className={`relative ${heightClass} w-full overflow-hidden rounded-lg border border-tactical-border bg-tactical-bg`}>
      <MapContainer center={center} zoom={zoom} className="h-full w-full" scrollWheelZoom={true}>
        <TileLayer
          className="tactical-tiles"
          attribution='&copy; <a href="https://www.openstreetmap.org/copyright">OSM</a>'
          url="https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png"
        />
        <MapClickHandler onMapClick={onMapClick} />

        {/* Seeded Patrol Beat Outlines */}
        {showBeats && beatsGeojson && (
          <GeoJSON
            key={beatKey}
            data={beatsGeojson}
            style={(feature) => ({
              color: feature?.properties?.covered === false ? "#EF4444" : "#475569",
              weight: feature?.properties?.covered === false ? 2 : 1,
              dashArray: feature?.properties?.covered === false ? undefined : "3 4",
              fillColor: feature?.properties?.covered === false ? "#EF4444" : "#334155",
              fillOpacity: feature?.properties?.covered === false ? 0.08 : 0.04,
            })}
            onEachFeature={(feature, layer) => {
              const p = feature?.properties;
              if (p?.name) {
                layer.bindTooltip(
                  `${p.name} (${p.covered === false ? "UNCOVERED" : "COVERED"})`,
                  { sticky: true, direction: "top" }
                );
              }
            }}
          />
        )}

        {/* PostGIS Coverage Vacuum Overlay */}
        {showVacuum && coverageVacuumGeojson && (
          <GeoJSON
            key={`${vacKey}-${highlightVacuum ? "p" : "s"}`}
            data={coverageVacuumGeojson}
            style={{
              color: "#EF4444",
              weight: 2.5,
              fillColor: "#EF4444",
              fillOpacity: highlightVacuum ? 0.34 : 0.24,
              className: highlightVacuum ? "coverage-vacuum-pulse" : "",
            }}
          />
        )}

        {/* Dynamic Road-Network Isochrone */}
        {isochroneGeojson && (
          <GeoJSON
            key={isoKey}
            data={isochroneGeojson}
            style={{
              color: "#06B6D4",
              weight: 2,
              fillColor: "#06B6D4",
              fillOpacity: 0.14,
            }}
          />
        )}

        {/* Optional Static Euclidean Circle for Evaluator Comparison */}
        {showEuclidean && euclideanGeojson && (
          <GeoJSON
            key={eucKey}
            data={euclideanGeojson}
            style={{
              color: "#F59E0B",
              weight: 1.5,
              dashArray: "6 6",
              fillColor: "#F59E0B",
              fillOpacity: 0.04,
            }}
          />
        )}

        {/* Rendezvous Destination & 50m Arrival Geofence */}
        {hasValidDest && (
          <>
            <Circle
              center={[destLat, destLon]}
              radius={geofenceRadiusM}
              pathOptions={{ color: "#10B981", weight: 2, fillColor: "#10B981", fillOpacity: 0.2 }}
            />
            <CircleMarker
              center={[destLat, destLon]}
              radius={8}
              pathOptions={{ color: "#ECFDF5", weight: 2, fillColor: "#10B981", fillOpacity: 1 }}
            >
              <Popup>
                <div className="text-xs font-mono text-slate-900">
                  <strong>RENDEZVOUS TARGET</strong>
                  <div>{destLat.toFixed(5)}, {destLon.toFixed(5)}</div>
                  <div>Arrival Geofence: {geofenceRadiusM}m</div>
                </div>
              </Popup>
            </CircleMarker>
          </>
        )}

        {/* Assigned or Patrolling Unit Route Polylines & Exact Markers */}
        {units.map((u) => {
          const coords = u.route_geojson?.coordinates;
          const color = u.state
            ? getStatusColor(u.state, u.is_straggler, u.is_offline).hex
            : u.is_offline
              ? "#EF4444"
              : getDutyColor(u.duty_status);
          return (
            <React.Fragment key={u.unit_id}>
              {coords && coords.length >= 2 && (
                <Polyline
                  positions={coords.map(([lon, lat]) => [lat, lon])}
                  pathOptions={{
                    color,
                    weight: 2.5,
                    opacity: 0.65,
                    dashArray: u.profile_type === "foot" ? "4 6" : undefined,
                  }}
                />
              )}
              {u.lat != null && u.lon != null && (
                <CircleMarker
                  center={[u.lat, u.lon]}
                  radius={u.duty_status === "RESERVE" ? 8 : 7}
                  pathOptions={{
                    color: "#0B0F14",
                    weight: 2,
                    fillColor: color,
                    fillOpacity: 0.95,
                  }}
                >
                  <Tooltip direction="top" offset={[0, -6]} opacity={0.9}>
                    <span className="font-mono text-[10px] font-bold">{u.callsign}</span>
                  </Tooltip>
                  <Popup>
                    <div className="min-w-[180px] space-y-1 text-xs font-mono text-slate-900">
                      <div className="font-bold">{u.callsign} ({u.rank})</div>
                      {u.station_id && <div>Station: {u.station_id}</div>}
                      {u.beat_name && <div>Beat: {u.beat_name}</div>}
                      <div>
                        Status: {u.is_offline ? "OFFLINE" : u.is_straggler ? "STRAGGLER" : (u.state || u.duty_status || "STANDBY")}
                      </div>
                      <div>Speed: {Number(u.speed_kmh || 0).toFixed(1)} km/h</div>
                      {u.eta_s != null && <div>ETA: {formatEta(u.eta_s)}</div>}
                      {u.distance_to_dest_m != null && <div>Dist: {Math.round(u.distance_to_dest_m)}m</div>}
                      {(u.is_offline || u.last_seen_age_s != null) && (
                        <div className={u.is_offline ? "font-semibold text-red-700" : "text-slate-600"}>
                          Last seen: {formatAge(u.last_seen_age_s)}
                        </div>
                      )}
                    </div>
                  </Popup>
                </CircleMarker>
              )}
            </React.Fragment>
          );
        })}
      </MapContainer>

      {showLegend && (
        <div className="pointer-events-none absolute bottom-3 left-3 z-[400] flex flex-wrap items-center gap-2.5 rounded-md border border-tactical-border bg-tactical-bg/90 px-2.5 py-1.5 font-mono text-[10px] text-slate-300 backdrop-blur">
          <span className="flex items-center gap-1"><span className="h-2 w-2 rounded-full bg-emerald-500" /> Patrolling</span>
          <span className="flex items-center gap-1"><span className="h-2 w-2 rounded-full bg-cyan-400" /> Reserve</span>
          <span className="flex items-center gap-1"><span className="h-2 w-2 rounded-full bg-amber-400" /> En Route / Op</span>
          {showVacuum && coverageVacuumGeojson && (
            <span className="flex items-center gap-1 text-red-300"><span className="h-2.5 w-2.5 rounded-sm border border-red-400 bg-red-500/40" /> Coverage Vacuum</span>
          )}
          {showBeats && beatsGeojson && (
            <span className="flex items-center gap-1 text-slate-400"><span className="h-2.5 w-2.5 rounded-sm border border-dashed border-slate-500" /> Beats</span>
          )}
        </div>
      )}
    </div>
  );
});
