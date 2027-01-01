import React, { useCallback, useEffect, useMemo, useState } from "react";
import { Filter, Radar, RefreshCw, Shield, Users } from "lucide-react";
import { api, wsUrl } from "../api/client";
import { DutyStatusBadge, formatAge } from "../components/StatusBadge";
import { TacticalMap } from "../components/TacticalMap";

const ZONE_CENTERS = {
  "ZONE-WEST": [9.952, 76.252],
  "ZONE-CENTRAL": [9.976, 76.286],
  "ZONE-ISLANDS": [10.008, 76.238],
  "ZONE-EAST": [9.992, 76.332],
  "ZONE-NORTH": [10.048, 76.322],
};

export function StationOverviewPage({ user, onCoverageCountChange }) {
  const isCityWide = user?.role === "ADMIN" || user?.scope === "CITY_WIDE";
  const [selectedZone, setSelectedZone] = useState(isCityWide ? "" : user?.zone_id || "");
  const [selectedStation, setSelectedStation] = useState("");
  const [zones, setZones] = useState([]);
  const [units, setUnits] = useState([]);
  const [coverage, setCoverage] = useState(null);
  const [errorMsg, setErrorMsg] = useState("");
  const [busyUnitId, setBusyUnitId] = useState("");

  const loadData = useCallback(async () => {
    try {
      setErrorMsg("");
      const [zRes, uRes, cRes] = await Promise.all([
        api.getZones(),
        api.getUnits(selectedZone || ""),
        api.getCoverage(selectedZone || "", false),
      ]);
      setZones(zRes.zones || []);
      setUnits(uRes.units || []);
      setCoverage(cRes);
      if (onCoverageCountChange) {
        onCoverageCountChange(cRes?.uncovered_beats || 0);
      }
    } catch (err) {
      setErrorMsg(err.message || "Failed to load patrol monitor.");
    }
  }, [selectedZone, onCoverageCountChange]);

  useEffect(() => {
    loadData();
  }, [loadData]);

  // Subscribe to zone WebSocket when viewing a single zone
  useEffect(() => {
    const wsZone = selectedZone || (!isCityWide ? user?.zone_id : "");
    if (!wsZone) return;
    let disposed = false;
    let sock = null;
    let reconnectTimer = null;
    let refetchTimer = null;

    function scheduleReload() {
      if (refetchTimer || disposed) return;
      refetchTimer = setTimeout(() => {
        refetchTimer = null;
        if (!disposed) loadData();
      }, 500);
    }

    function connect() {
      if (disposed) return;
      sock = new WebSocket(wsUrl(`/ws/v1/zones/${wsZone}`));
      sock.onmessage = (evt) => {
        try {
          const msg = JSON.parse(evt.data);
          if (msg.event === "zone_snapshot" && msg.payload) {
            if (msg.payload.units) setUnits(msg.payload.units);
            if (msg.payload.coverage) setCoverage(msg.payload.coverage);
          } else {
            scheduleReload();
          }
        } catch {
          // ignore
        }
      };
      sock.onclose = () => {
        if (!disposed) reconnectTimer = setTimeout(connect, 4000);
      };
    }

    connect();
    const poll = setInterval(() => {
      if (!document.hidden) loadData();
    }, 15000);

    return () => {
      disposed = true;
      clearTimeout(reconnectTimer);
      clearTimeout(refetchTimer);
      clearInterval(poll);
      if (sock) sock.close();
    };
  }, [selectedZone, isCityWide, user?.zone_id, loadData]);

  const operationalUnits = useMemo(
    () => units.filter((u) => String(u.rank || "").toUpperCase() !== "ADMIN"),
    [units]
  );

  const stations = useMemo(() => {
    const s = new Set(operationalUnits.map((u) => u.station_id).filter(Boolean));
    return Array.from(s).sort();
  }, [operationalUnits]);

  const filteredUnits = useMemo(
    () =>
      selectedStation
        ? operationalUnits.filter((u) => u.station_id === selectedStation)
        : operationalUnits,
    [operationalUnits, selectedStation]
  );

  const counts = useMemo(() => {
    const out = { total: filteredUnits.length, patrolling: 0, onOp: 0, reserve: 0, offDuty: 0 };
    for (const u of filteredUnits) {
      const ds = u.active_operation_id
        ? "ON_OPERATION"
        : String(u.duty_status || "PATROLLING").toUpperCase();
      if (ds === "ON_OPERATION") out.onOp += 1;
      else if (ds === "RESERVE") out.reserve += 1;
      else if (ds === "OFF_DUTY") out.offDuty += 1;
      else out.patrolling += 1;
    }
    return out;
  }, [filteredUnits]);

  async function handleDutyChange(unitId, nextStatus) {
    setBusyUnitId(unitId);
    try {
      setErrorMsg("");
      await api.updateDutyStatus(unitId, nextStatus);
      await loadData();
    } catch (err) {
      setErrorMsg(err.message);
    } finally {
      setBusyUnitId("");
    }
  }

  const mapCenter = selectedZone ? ZONE_CENTERS[selectedZone] : [9.978, 76.286];
  const mapZoom = selectedZone ? 13 : 12;

  return (
    <div className="mx-auto max-w-[1440px] space-y-5 p-5">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="flex items-center gap-2 text-lg font-bold tracking-tight text-slate-100">
            <Radar className="h-5 w-5 text-cyan-400" />
            Station Patrol Force Monitor
          </h1>
          <p className="font-mono text-[11px] text-slate-400">
            Scope: {selectedZone || "ALL KOCHI ZONES"}
            {selectedStation ? ` • ${selectedStation}` : ""} • Live unit locations & beat coverage
          </p>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          {isCityWide && (
            <div className="flex items-center gap-1.5 rounded-md border border-tactical-border bg-tactical-panel px-2.5 py-1.5">
              <Shield className="h-3.5 w-3.5 text-slate-400" />
              <select
                value={selectedZone}
                onChange={(e) => {
                  setSelectedZone(e.target.value);
                  setSelectedStation("");
                }}
                className="bg-transparent font-mono text-xs text-slate-100 focus:outline-none"
              >
                <option value="" className="bg-tactical-bg">All Zones</option>
                {zones.map((z) => (
                  <option key={z.id} value={z.id} className="bg-tactical-bg">
                    {z.id}
                  </option>
                ))}
              </select>
            </div>
          )}

          <div className="flex items-center gap-1.5 rounded-md border border-tactical-border bg-tactical-panel px-2.5 py-1.5">
            <Filter className="h-3.5 w-3.5 text-slate-400" />
            <select
              value={selectedStation}
              onChange={(e) => setSelectedStation(e.target.value)}
              className="bg-transparent font-mono text-xs text-slate-100 focus:outline-none"
            >
              <option value="" className="bg-tactical-bg">All Stations</option>
              {stations.map((s) => (
                <option key={s} value={s} className="bg-tactical-bg">
                  {s}
                </option>
              ))}
            </select>
          </div>

          <button
            type="button"
            onClick={loadData}
            className="flex items-center gap-1.5 rounded-md border border-tactical-border bg-tactical-panel px-3 py-1.5 text-xs text-slate-200 hover:border-cyan-500/50"
          >
            <RefreshCw className="h-3.5 w-3.5" /> Refresh
          </button>
        </div>
      </div>

      {errorMsg && (
        <div className="rounded-md border border-red-500/40 bg-red-500/10 px-4 py-2 text-xs text-red-300">
          {errorMsg}
        </div>
      )}

      {/* Summary Strip */}
      <div className="grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-6">
        <div className="rounded-lg border border-tactical-border bg-tactical-panel p-3">
          <div className="font-mono text-[10px] text-slate-400">TOTAL UNITS</div>
          <div className="mt-1 font-mono text-xl font-bold text-slate-100">{counts.total}</div>
        </div>
        <div className="rounded-lg border border-tactical-border bg-tactical-panel p-3">
          <div className="font-mono text-[10px] text-emerald-400">PATROLLING</div>
          <div className="mt-1 font-mono text-xl font-bold text-emerald-300">{counts.patrolling}</div>
        </div>
        <div className="rounded-lg border border-tactical-border bg-tactical-panel p-3">
          <div className="font-mono text-[10px] text-amber-400">ON OPERATION</div>
          <div className="mt-1 font-mono text-xl font-bold text-amber-300">{counts.onOp}</div>
        </div>
        <div className="rounded-lg border border-tactical-border bg-tactical-panel p-3">
          <div className="font-mono text-[10px] text-cyan-400">RESERVE</div>
          <div className="mt-1 font-mono text-xl font-bold text-cyan-300">{counts.reserve}</div>
        </div>
        <div className="rounded-lg border border-tactical-border bg-tactical-panel p-3">
          <div className="font-mono text-[10px] text-slate-400">OFF DUTY</div>
          <div className="mt-1 font-mono text-xl font-bold text-slate-300">{counts.offDuty}</div>
        </div>
        <div className="rounded-lg border border-tactical-border bg-tactical-panel p-3">
          <div className="font-mono text-[10px] text-slate-400">BEAT COVERAGE</div>
          <div
            className={`mt-1 font-mono text-xl font-bold ${
              (coverage?.uncovered_beats || 0) > 0 ? "text-red-300" : "text-emerald-300"
            }`}
          >
            {coverage?.coverage_pct ?? 100}%
          </div>
        </div>
      </div>

      {/* Map */}
      <TacticalMap
        beatsGeojson={coverage?.beats_geojson}
        showBeats={true}
        coverageVacuumGeojson={coverage?.vacuum_geojson}
        showVacuum={true}
        units={filteredUnits}
        heightClass="h-[420px]"
        centerOverride={mapCenter}
        zoom={mapZoom}
      />

      {/* Patrol Force Table */}
      <div className="rounded-lg border border-tactical-border bg-tactical-panel">
        <div className="flex items-center justify-between border-b border-tactical-border px-4 py-3">
          <span className="flex items-center gap-2 font-mono text-xs font-bold uppercase tracking-wider text-slate-200">
            <Users className="h-4 w-4 text-cyan-400" />
            Assigned Forces ({filteredUnits.length})
          </span>
        </div>
        <div className="overflow-x-auto">
          <table className="w-full text-left text-xs">
            <thead>
              <tr className="border-b border-tactical-border font-mono text-[10px] uppercase text-slate-400">
                <th className="px-4 py-2.5">Callsign</th>
                <th className="px-4 py-2.5">Rank</th>
                <th className="px-4 py-2.5">Station</th>
                <th className="px-4 py-2.5">Home Beat</th>
                <th className="px-4 py-2.5">Duty Status</th>
                <th className="px-4 py-2.5">Location</th>
                <th className="px-4 py-2.5">Speed</th>
                <th className="px-4 py-2.5">Last Seen</th>
                <th className="px-4 py-2.5 text-right">Set Duty</th>
              </tr>
            </thead>
            <tbody>
              {filteredUnits.map((u) => {
                const effDuty = u.active_operation_id ? "ON_OPERATION" : (u.duty_status || "PATROLLING");
                const ageS = u.ts ? (Date.now() - new Date(u.ts).getTime()) / 1000 : null;
                return (
                  <tr key={u.unit_id} className="border-b border-tactical-border/50 text-slate-200">
                    <td className="px-4 py-2.5 font-mono font-bold text-slate-100">{u.callsign}</td>
                    <td className="px-4 py-2.5 font-mono text-slate-300">{u.rank}</td>
                    <td className="px-4 py-2.5 font-mono text-[11px] text-slate-400">{u.station_id}</td>
                    <td className="px-4 py-2.5 text-[11px] text-slate-300">{u.beat_name || u.beat_id || "--"}</td>
                    <td className="px-4 py-2.5">
                      <DutyStatusBadge dutyStatus={effDuty} />
                    </td>
                    <td className="px-4 py-2.5 font-mono text-[11px] text-slate-400">
                      {u.lat != null && u.lon != null
                        ? `${Number(u.lat).toFixed(4)}, ${Number(u.lon).toFixed(4)}`
                        : "N/A"}
                    </td>
                    <td className="px-4 py-2.5 font-mono text-[11px]">
                      {Number(u.speed_kmh || 0).toFixed(1)} km/h
                    </td>
                    <td className="px-4 py-2.5 font-mono text-[11px] text-slate-400">
                      {u.source === "SEED" ? "standby" : formatAge(ageS)}
                    </td>
                    <td className="px-4 py-2.5 text-right">
                      {u.active_operation_id ? (
                        <span className="font-mono text-[10px] text-amber-300">
                          Op: {u.active_operation_id}
                        </span>
                      ) : (
                        <select
                          disabled={busyUnitId === u.unit_id}
                          value={effDuty}
                          onChange={(e) => handleDutyChange(u.unit_id, e.target.value)}
                          className="rounded border border-tactical-border bg-tactical-bg px-2 py-1 font-mono text-[10px] text-slate-200 focus:border-cyan-500 focus:outline-none"
                        >
                          <option value="PATROLLING">PATROLLING</option>
                          <option value="RESERVE">RESERVE</option>
                          <option value="OFF_DUTY">OFF_DUTY</option>
                        </select>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  );
}
