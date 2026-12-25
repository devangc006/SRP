import React, { useMemo } from "react";
import { Circle, CircleMarker, GeoJSON, MapContainer, Polyline, Popup, TileLayer, useMapEvents } from "react-leaflet";
import { formatAge, formatEta, getStatusColor } from "./StatusBadge";

const KOCHI_CENTER = [9.974, 76.282];

function geojsonKey(prefix, geojson) {
  const coords = geojson?.coordinates;
  if (!Array.isArray(coords) || coords.length === 0) return `${prefix}-empty`;
  const ring = Array.isArray(coords[0]?.[0]) ? coords[0] : coords;
  if (!Array.isArray(ring) || ring.length === 0) return `${prefix}-0`;
  const first = ring[0];
  const mid = ring[Math.floor(ring.length / 2)];
  const last = ring[ring.length - 1];
  return `${prefix}-${ring.length}-${first?.[0]}-${first?.[1]}-${mid?.[0]}-${mid?.[1]}-${last?.[0]}-${last?.[1]}`;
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
  units = [],
  onMapClick,
  geofenceRadiusM = 50,
}) {
  const hasValidDest = Number.isFinite(destLat) && Number.isFinite(destLon);
  const center = hasValidDest ? [destLat, destLon] : KOCHI_CENTER;
  const isoKey = useMemo(() => geojsonKey("iso", isochroneGeojson), [isochroneGeojson]);
  const eucKey = useMemo(() => geojsonKey("euc", euclideanGeojson), [euclideanGeojson]);

  return (
    <div className="relative h-[580px] w-full overflow-hidden rounded-lg border border-tactical-border bg-tactical-bg">
      <MapContainer center={center} zoom={12} className="h-full w-full" scrollWheelZoom={true}>
        <TileLayer
          className="tactical-tiles"
          attribution='&copy; <a href="https://www.openstreetmap.org/copyright">OSM</a>'
          url="https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png"
        />
        <MapClickHandler onMapClick={onMapClick} />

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

        {/* Assigned Unit Route Polylines & Exact Markers */}
        {units.map((u) => {
          const coords = u.route_geojson?.coordinates;
          const color = getStatusColor(u.state, u.is_straggler, u.is_offline).hex;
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
                  radius={7}
                  pathOptions={{
                    color: "#0B0F14",
                    weight: 2,
                    fillColor: color,
                    fillOpacity: 0.95,
                  }}
                >
                  <Popup>
                    <div className="min-w-[170px] space-y-1 text-xs font-mono text-slate-900">
                      <div className="font-bold">{u.callsign} ({u.rank})</div>
                      <div>State: {u.is_offline ? "OFFLINE" : u.is_straggler ? "STRAGGLER" : (u.state || "STANDBY")}</div>
                      <div>Speed: {Number(u.speed_kmh || 0).toFixed(1)} km/h</div>
                      <div>ETA: {formatEta(u.eta_s)}</div>
                      {u.distance_to_dest_m != null && <div>Dist: {Math.round(u.distance_to_dest_m)}m</div>}
                      {u.is_offline && (
                        <div className="font-semibold text-red-700">Last seen: {formatAge(u.last_seen_age_s)}</div>
                      )}
                    </div>
                  </Popup>
                </CircleMarker>
              )}
            </React.Fragment>
          );
        })}
      </MapContainer>
    </div>
  );
});
