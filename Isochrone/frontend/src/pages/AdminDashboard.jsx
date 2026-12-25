import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  Activity,
  AlertTriangle,
  Crosshair,
  LogOut,
  Play,
  Radio,
  RefreshCw,
  Sliders,
  Square,
  Wifi,
} from "lucide-react";
import { api, wsUrl } from "../api/client";
import { formatAge, formatEta, StatusBadge } from "../components/StatusBadge";
import { TacticalMap } from "../components/TacticalMap";

export function AdminDashboard({ user, onLogout }) {
  const [units, setUnits] = useState([]);
  const [activeOp, setActiveOp] = useState(null);
  const [traffic, setTraffic] = useState(null);
  const [simRunning, setSimRunning] = useState(false);

  // Operation builder form
  const [title, setTitle] = useState("Operation Malabar Containment");
  const [destLat, setDestLat] = useState(9.9742);
  const [destLon, setDestLon] = useState(76.2815);
  const [deadlineMin, setDeadlineMin] = useState(15);
  const [profile, setProfile] = useState("car");
  const [selectedUnitIds, setSelectedUnitIds] = useState([]);
  const [showEuclidean, setShowEuclidean] = useState(false);
  const [dropPinMode, setDropPinMode] = useState(true);
  const [errorMsg, setErrorMsg] = useState("");
  const [busy, setBusy] = useState(false);
  const corridorTimersRef = useRef({});

  useEffect(() => {
    const timers = corridorTimersRef.current;
    return () => {
      Object.values(timers).forEach((t) => clearTimeout(t));
    };
  }, []);

  async function loadInitial() {
    try {
      const [uRes, oRes, tRes, sRes] = await Promise.all([
        api.getUnits(),
        api.getOperations(true),
        api.getTraffic(),
        api.getSimulator(),
      ]);
      const allUnits = uRes.units || [];
      setUnits(allUnits);
      setSelectedUnitIds(
        allUnits.filter((u) => u.rank.toUpperCase() !== "ADMIN").map((u) => u.unit_id)
      );
      setTraffic(tRes);
      setSimRunning(Boolean(sRes.running));

      const ops = oRes.operations || [];
      if (ops.length > 0) {
        const state = await api.getOperation(ops[0].id, "Admin");
        setActiveOp(state);
        setDestLat(state.dest_lat);
        setDestLon(state.dest_lon);
      }
    } catch (err) {
      setErrorMsg(err.message);
    }
  }

  useEffect(() => {
    loadInitial();
  }, []);

  // Subscribe to operation WebSocket with reconnect; only poll operation when WS is down.
  useEffect(() => {
    if (!activeOp?.id) return;
    const opId = activeOp.id;
    let disposed = false;
    let wsOpen = false;
    let sock = null;
    let reconnectTimer = null;

    function connect() {
      if (disposed) return;
      sock = new WebSocket(wsUrl(`/ws/v1/operations/${opId}`));

      sock.onopen = () => {
        wsOpen = true;
      };

      sock.onmessage = (evt) => {
        try {
          const msg = JSON.parse(evt.data);
          if (msg.event === "operation_snapshot" || msg.event === "operation_updated") {
            setActiveOp(msg.payload);
          } else {
            api.getOperation(opId, "Admin").then(setActiveOp).catch(() => {});
          }
        } catch {
          // ignore parse errors
        }
      };

      sock.onclose = () => {
        wsOpen = false;
        if (!disposed) {
          reconnectTimer = setTimeout(connect, 3000);
        }
      };

      sock.onerror = () => {
        wsOpen = false;
      };
    }

    connect();

    const opFallbackTimer = setInterval(async () => {
      if (wsOpen || document.hidden) return;
      try {
        setActiveOp(await api.getOperation(opId, "Admin"));
      } catch {
        // ignore transient poll errors
      }
    }, 5000);

    const trafficTimer = setInterval(async () => {
      if (document.hidden) return;
      try {
        setTraffic(await api.getTraffic());
      } catch {
        // ignore transient poll errors
      }
    }, 15000);

    return () => {
      disposed = true;
      clearTimeout(reconnectTimer);
      clearInterval(opFallbackTimer);
      clearInterval(trafficTimer);
      if (sock) sock.close();
    };
  }, [activeOp?.id]);

  async function handleCreateOrRelocate(isRelocate = false) {
    setBusy(true);
    setErrorMsg("");
    try {
      if (isRelocate && activeOp?.id) {
        const state = await api.relocateOperation(activeOp.id, {
          dest_lat: Number(destLat),
          dest_lon: Number(destLon),
          deadline_minutes: Number(deadlineMin),
          unit_ids: selectedUnitIds,
        });
        setActiveOp(state);
      } else {
        const state = await api.createOperation({
          title,
          dest_lat: Number(destLat),
          dest_lon: Number(destLon),
          deadline_minutes: Number(deadlineMin),
          unit_ids: selectedUnitIds,
          routing_profile: profile,
        });
        setActiveOp(state);
      }
    } catch (err) {
      setErrorMsg(err.message);
    } finally {
      setBusy(false);
    }
  }

  async function handleRecalculate() {
    if (!activeOp?.id) return;
    setBusy(true);
    try {
      const state = await api.recalculateOperation(activeOp.id);
      setActiveOp(state);
    } catch (err) {
      setErrorMsg(err.message);
    } finally {
      setBusy(false);
    }
  }

  async function handleToggleSim() {
    setErrorMsg("");
    try {
      const action = simRunning ? "stop" : "start";
      const res = await api.controlSimulator({ action });
      setSimRunning(Boolean(res.running));
    } catch (err) {
      setErrorMsg(err.message);
    }
  }

  async function handleTrafficMode(mode, preset) {
    setErrorMsg("");
    try {
      const res = await api.setTrafficMode(mode, preset);
      setTraffic(res);
      if (activeOp?.id) {
        setActiveOp(await api.getOperation(activeOp.id, "Admin"));
      }
    } catch (err) {
      setErrorMsg(err.message);
    }
  }

  function handleCorridorSlider(corridorId, factor) {
    const numFactor = Number(factor);
    setErrorMsg("");
    // Optimistically update slider UI immediately, debounce network call to avoid flooding Valhalla/Supabase.
    setTraffic((prev) =>
      prev
        ? {
            ...prev,
            corridors: (prev.corridors || []).map((c) =>
              c.corridor_id === corridorId
                ? {
                    ...c,
                    congestion_factor: numFactor,
                    current_speed_kmh: Number((c.free_flow_kmh / numFactor).toFixed(1)),
                  }
                : c
            ),
          }
        : prev
    );
    if (corridorTimersRef.current[corridorId]) {
      clearTimeout(corridorTimersRef.current[corridorId]);
    }
    corridorTimersRef.current[corridorId] = setTimeout(async () => {
      try {
        const res = await api.setCorridorCongestion(corridorId, numFactor);
        setTraffic(res.snapshot);
      } catch (err) {
        setErrorMsg(err.message);
      }
    }, 200);
  }

  const handleMapClick = useCallback((lat, lon) => {
    setDestLat(Number(lat.toFixed(5)));
    setDestLon(Number(lon.toFixed(5)));
  }, []);

  async function handleStragglerToggle(unit) {
    setErrorMsg("");
    try {
      const action = unit.is_straggler ? "clear_straggler" : "inject_straggler";
      await api.controlSimulator({ action, unit_id: unit.unit_id });
      if (activeOp?.id) {
        setActiveOp(await api.getOperation(activeOp.id, "Admin"));
      }
    } catch (err) {
      setErrorMsg(err.message);
    }
  }

  const nonAdminUnits = useMemo(
    () => units.filter((u) => u.rank.toUpperCase() !== "ADMIN"),
    [units]
  );

  const displayedUnits = useMemo(() => {
    if (activeOp?.units?.length) return activeOp.units;
    return units;
  }, [activeOp, units]);

  const connectedCount = activeOp?.summary?.connected_ws_units ?? 0;

  return (
    <div className="min-h-screen bg-tactical-bg text-slate-100">
      {/* Top Command Header */}
      <header className="border-b border-tactical-border bg-tactical-surface px-4 py-3">
        <div className="mx-auto flex max-w-[1600px] flex-wrap items-center justify-between gap-3">
          <div className="flex items-center gap-3">
            <div className="flex h-9 w-9 items-center justify-center rounded-md border border-cyan-500/40 bg-cyan-500/10 text-cyan-300">
              <Radio className="h-5 w-5" />
            </div>
            <div>
              <h1 className="text-sm font-bold uppercase tracking-wider text-slate-100">
                Kochi City Police — Tactical Convergence Command
              </h1>
              <p className="text-xs font-mono text-slate-400">
                Pillar 2 Dynamic Isochrone Engine • {traffic?.source_label || "SIMULATED"}
              </p>
            </div>
          </div>

          <div className="flex flex-wrap items-center gap-2.5">
            <div className="flex items-center gap-2 rounded-md border border-emerald-500/40 bg-emerald-500/10 px-3 py-1.5 text-xs font-mono font-semibold text-emerald-300">
              <Wifi className="h-3.5 w-3.5" />
              Connected Units: {connectedCount} Online
            </div>

            {activeOp?.summary && (
              <div className="rounded-md border border-tactical-border bg-tactical-bg px-3 py-1.5 text-xs font-mono text-slate-200">
                {activeOp.summary.summary_text}
              </div>
            )}

            {user && (
              <div className="rounded-md border border-cyan-500/40 bg-cyan-500/10 px-3 py-1.5 text-xs font-mono text-cyan-200">
                {user.badge_no} • {user.rank}
              </div>
            )}

            {onLogout && (
              <button
                type="button"
                onClick={onLogout}
                className="inline-flex items-center gap-1.5 rounded-md border border-slate-700 bg-slate-800 px-3 py-1.5 text-xs font-medium text-slate-200 hover:bg-slate-700"
              >
                <LogOut className="h-3.5 w-3.5" />
                Sign Out
              </button>
            )}
          </div>
        </div>
      </header>

      {errorMsg && (
        <div className="mx-auto mt-3 max-w-[1600px] px-4">
          <div className="rounded border border-red-500/40 bg-red-500/10 px-3 py-2 text-xs font-mono text-red-300">
            {errorMsg}
          </div>
        </div>
      )}

      <main className="mx-auto grid max-w-[1600px] grid-cols-1 gap-4 p-4 lg:grid-cols-12">
        {/* Left Sidebar: Operation & Traffic Controls */}
        <section className="space-y-4 lg:col-span-4">
          {/* Operation & Rendezvous Controller */}
          <div className="rounded-lg border border-tactical-border bg-tactical-surface p-4">
            <div className="mb-3 flex items-center justify-between">
              <h2 className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-slate-200">
                <Crosshair className="h-4 w-4 text-cyan-400" />
                Operation & Rendezvous Controller
              </h2>
              <button
                type="button"
                onClick={() => setDropPinMode((v) => !v)}
                className={`rounded px-2 py-0.5 text-[11px] font-mono border ${
                  dropPinMode
                    ? "border-cyan-500/50 bg-cyan-500/15 text-cyan-300"
                    : "border-tactical-border bg-tactical-bg text-slate-400"
                }`}
              >
                {dropPinMode ? "Map Click: Drop Pin ON" : "Map Click: OFF"}
              </button>
            </div>

            <div className="space-y-2.5 text-xs">
              <div>
                <label className="mb-1 block font-mono text-slate-400">Operation Title</label>
                <input
                  value={title}
                  onChange={(e) => setTitle(e.target.value)}
                  className="w-full rounded border border-tactical-border bg-tactical-bg px-2.5 py-1.5 text-slate-100 focus:border-cyan-500 focus:outline-none"
                />
              </div>

              <div className="grid grid-cols-2 gap-2">
                <div>
                  <label className="mb-1 block font-mono text-slate-400">Dest Lat</label>
                  <input
                    type="number"
                    step="0.0001"
                    value={destLat}
                    onChange={(e) => {
                      const v = parseFloat(e.target.value);
                      if (Number.isFinite(v)) setDestLat(v);
                    }}
                    className="w-full rounded border border-tactical-border bg-tactical-bg px-2.5 py-1.5 font-mono text-slate-100"
                  />
                </div>
                <div>
                  <label className="mb-1 block font-mono text-slate-400">Dest Lon</label>
                  <input
                    type="number"
                    step="0.0001"
                    value={destLon}
                    onChange={(e) => {
                      const v = parseFloat(e.target.value);
                      if (Number.isFinite(v)) setDestLon(v);
                    }}
                    className="w-full rounded border border-tactical-border bg-tactical-bg px-2.5 py-1.5 font-mono text-slate-100"
                  />
                </div>
              </div>

              <div className="grid grid-cols-2 gap-2">
                <div>
                  <label className="mb-1 block font-mono text-slate-400">Deadline (T+ min)</label>
                  <input
                    type="number"
                    min="2"
                    max="120"
                    value={deadlineMin}
                    onChange={(e) => setDeadlineMin(Number(e.target.value))}
                    className="w-full rounded border border-tactical-border bg-tactical-bg px-2.5 py-1.5 font-mono text-slate-100"
                  />
                </div>
                <div>
                  <label className="mb-1 block font-mono text-slate-400">Isochrone Profile</label>
                  <select
                    value={profile}
                    onChange={(e) => setProfile(e.target.value)}
                    className="w-full rounded border border-tactical-border bg-tactical-bg px-2.5 py-1.5 font-mono text-slate-100"
                  >
                    <option value="car">Patrol Vehicle (car)</option>
                    <option value="foot">Foot Beat (foot)</option>
                  </select>
                </div>
              </div>

              <div>
                <div className="mb-1 flex items-center justify-between font-mono text-slate-400">
                  <span>Assigned Kochi Units ({selectedUnitIds.length})</span>
                  <button
                    type="button"
                    onClick={() =>
                      setSelectedUnitIds(
                        selectedUnitIds.length === nonAdminUnits.length
                          ? []
                          : nonAdminUnits.map((u) => u.unit_id)
                      )
                    }
                    className="text-cyan-400 hover:underline"
                  >
                    Toggle All
                  </button>
                </div>
                <div className="grid max-h-28 grid-cols-2 gap-1 overflow-y-auto rounded border border-tactical-border bg-tactical-bg p-2">
                  {nonAdminUnits.map((u) => {
                      const checked = selectedUnitIds.includes(u.unit_id);
                      return (
                        <label key={u.unit_id} className="flex cursor-pointer items-center gap-1.5 font-mono text-[11px]">
                          <input
                            type="checkbox"
                            checked={checked}
                            onChange={() =>
                              setSelectedUnitIds((prev) =>
                                checked ? prev.filter((id) => id !== u.unit_id) : [...prev, u.unit_id]
                              )
                            }
                          />
                          <span className="truncate">{u.callsign}</span>
                        </label>
                      );
                    })}
                </div>
              </div>

              <div className="flex flex-wrap gap-2 pt-1">
                <button
                  type="button"
                  disabled={busy}
                  onClick={() => handleCreateOrRelocate(false)}
                  className="flex-1 rounded bg-cyan-600 px-3 py-2 font-semibold text-white hover:bg-cyan-500 disabled:opacity-50"
                >
                  Launch New Operation
                </button>
                {activeOp && (
                  <button
                    type="button"
                    disabled={busy}
                    onClick={() => handleCreateOrRelocate(true)}
                    className="rounded border border-amber-500/40 bg-amber-500/15 px-3 py-2 font-semibold text-amber-300 hover:bg-amber-500/25 disabled:opacity-50"
                  >
                    Relocate Pin
                  </button>
                )}
                {activeOp && (
                  <button
                    type="button"
                    disabled={busy}
                    onClick={handleRecalculate}
                    title="Force Live Recalculation"
                    className="rounded border border-tactical-border bg-tactical-bg px-2.5 py-2 text-slate-200 hover:bg-slate-800"
                  >
                    <RefreshCw className="h-4 w-4" />
                  </button>
                )}
              </div>
            </div>
          </div>

          {/* Traffic & Simulation Controls */}
          <div className="rounded-lg border border-tactical-border bg-tactical-surface p-4">
            <h2 className="mb-3 flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-slate-200">
              <Sliders className="h-4 w-4 text-amber-400" />
              Traffic & Fleet Simulation
            </h2>

            <div className="mb-3 flex flex-wrap items-center gap-2">
              <button
                type="button"
                onClick={handleToggleSim}
                className={`inline-flex items-center gap-1.5 rounded px-3 py-1.5 text-xs font-semibold ${
                  simRunning
                    ? "bg-red-600 text-white hover:bg-red-500"
                    : "bg-emerald-600 text-white hover:bg-emerald-500"
                }`}
              >
                {simRunning ? <Square className="h-3.5 w-3.5" /> : <Play className="h-3.5 w-3.5" />}
                {simRunning ? "Stop Fleet Simulator" : "Start Fleet Simulator"}
              </button>

              <label className="flex cursor-pointer items-center gap-1.5 rounded border border-tactical-border bg-tactical-bg px-2.5 py-1.5 text-xs font-mono text-slate-300">
                <input
                  type="checkbox"
                  checked={showEuclidean}
                  onChange={(e) => setShowEuclidean(e.target.checked)}
                />
                Euclidean Circle
              </label>
            </div>

            <div className="mb-3 grid grid-cols-2 gap-1.5 text-[11px] font-mono">
              <button
                type="button"
                onClick={() => handleTrafficMode("LIVE_TOMTOM", null)}
                className={`rounded border px-2 py-1.5 ${
                  traffic?.mode === "LIVE_TOMTOM"
                    ? "border-emerald-500 bg-emerald-500/20 text-emerald-300"
                    : "border-tactical-border bg-tactical-bg text-slate-400"
                }`}
              >
                LIVE TRAFFIC (TomTom)
              </button>
              <button
                type="button"
                onClick={() => handleTrafficMode("SIMULATED", "KOCHI_PEAK")}
                className={`rounded border px-2 py-1.5 ${
                  traffic?.mode === "SIMULATED" && traffic?.preset === "KOCHI_PEAK"
                    ? "border-amber-500 bg-amber-500/20 text-amber-300"
                    : "border-tactical-border bg-tactical-bg text-slate-400"
                }`}
              >
                SIMULATED: Peak
              </button>
              <button
                type="button"
                onClick={() => handleTrafficMode("SIMULATED", "KOCHI_OFF_PEAK")}
                className={`rounded border px-2 py-1.5 ${
                  traffic?.mode === "SIMULATED" && traffic?.preset === "KOCHI_OFF_PEAK"
                    ? "border-cyan-500 bg-cyan-500/20 text-cyan-300"
                    : "border-tactical-border bg-tactical-bg text-slate-400"
                }`}
              >
                SIMULATED: Off-Peak
              </button>
              <button
                type="button"
                onClick={() => handleTrafficMode("SIMULATED", "BRIDGE_LOCKDOWN")}
                className={`rounded border px-2 py-1.5 ${
                  traffic?.mode === "SIMULATED" && traffic?.preset === "BRIDGE_LOCKDOWN"
                    ? "border-red-500 bg-red-500/20 text-red-300"
                    : "border-tactical-border bg-tactical-bg text-slate-400"
                }`}
              >
                Bridge Lockdown
              </button>
            </div>

            {traffic?.last_error && (
              <p className="mb-2 text-[11px] font-mono text-amber-400">{traffic.last_error}</p>
            )}

            <div className="space-y-2">
              {(traffic?.corridors || []).map((c) => (
                <div key={c.corridor_id} className="rounded border border-tactical-border bg-tactical-bg p-2">
                  <div className="flex items-center justify-between text-[11px] font-mono">
                    <span className="truncate font-semibold text-slate-200">{c.name.split("(")[0]}</span>
                    <span className="text-amber-300">
                      {c.current_speed_kmh} km/h ({c.congestion_factor}x)
                    </span>
                  </div>
                  <input
                    type="range"
                    min="1.0"
                    max="5.0"
                    step="0.25"
                    value={c.congestion_factor}
                    onChange={(e) => handleCorridorSlider(c.corridor_id, e.target.value)}
                    className="mt-1 w-full accent-amber-500"
                  />
                </div>
              ))}
            </div>
          </div>
        </section>

        {/* Right Main Column: Tactical Map & Convergence Table */}
        <section className="space-y-4 lg:col-span-8">
          <TacticalMap
            destLat={activeOp?.dest_lat ?? destLat}
            destLon={activeOp?.dest_lon ?? destLon}
            isochroneGeojson={activeOp?.isochrone_geojson}
            euclideanGeojson={activeOp?.euclidean_circle_geojson}
            showEuclidean={showEuclidean}
            units={displayedUnits}
            onMapClick={dropPinMode ? handleMapClick : undefined}
          />

          {/* Live Unit Convergence Roster */}
          <div className="rounded-lg border border-tactical-border bg-tactical-surface p-4">
            <div className="mb-3 flex items-center justify-between">
              <h2 className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-slate-200">
                <Activity className="h-4 w-4 text-emerald-400" />
                Live Unit Convergence Matrix
              </h2>
              {activeOp && (
                <span className="text-xs font-mono text-cyan-300">
                  Deadline Remaining: {formatEta(activeOp.remaining_s)}
                </span>
              )}
            </div>

            <div className="overflow-x-auto">
              <table className="w-full text-left text-xs font-mono">
                <thead className="border-b border-tactical-border text-[11px] uppercase text-slate-400">
                  <tr>
                    <th className="py-2 pr-3">Unit</th>
                    <th className="py-2 pr-3">Zone</th>
                    <th className="py-2 pr-3">State</th>
                    <th className="py-2 pr-3">Speed</th>
                    <th className="py-2 pr-3">ETA</th>
                    <th className="py-2 pr-3">Dist</th>
                    <th className="py-2 text-right">Actions</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-tactical-border/70">
                  {displayedUnits.map((u) => (
                    <tr key={u.unit_id} className="hover:bg-tactical-bg/60">
                      <td className="py-2 pr-3">
                        <div className="font-semibold text-slate-100">{u.callsign}</div>
                        <div className="text-[10px] text-slate-400">
                          {u.rank} • {u.profile_type}
                        </div>
                      </td>
                      <td className="py-2 pr-3 text-slate-300">{u.zone_id}</td>
                      <td className="py-2 pr-3">
                        <StatusBadge state={u.state} isStraggler={u.is_straggler} isOffline={u.is_offline} />
                        {u.is_offline && (
                          <div className="mt-0.5 text-[10px] text-red-400">
                            last seen {formatAge(u.last_seen_age_s)}
                          </div>
                        )}
                      </td>
                      <td className="py-2 pr-3 text-slate-300">{Number(u.speed_kmh || 0).toFixed(1)} km/h</td>
                      <td className="py-2 pr-3 text-slate-200">{formatEta(u.eta_s)}</td>
                      <td className="py-2 pr-3 text-slate-300">
                        {u.distance_to_dest_m != null ? `${Math.round(u.distance_to_dest_m)}m` : "--"}
                      </td>
                      <td className="py-2 text-right">
                        <div className="inline-flex items-center gap-1.5">
                          {activeOp && (
                            <button
                              type="button"
                              onClick={() => handleStragglerToggle(u)}
                              className={`inline-flex items-center gap-1 rounded border px-2 py-1 text-[10px] ${
                                u.is_straggler
                                  ? "border-emerald-500/40 bg-emerald-500/10 text-emerald-300"
                                  : "border-red-500/40 bg-red-500/10 text-red-300"
                              }`}
                            >
                              <AlertTriangle className="h-3 w-3" />
                              {u.is_straggler ? "Clear Slow" : "Straggler"}
                            </button>
                          )}
                        </div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        </section>
      </main>
    </div>
  );
}
