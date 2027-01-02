import React, { useCallback, useEffect, useState } from "react";
import { useNavigate } from "react-router-dom";
import {
  Activity,
  AlertTriangle,
  ArrowRight,
  CheckCircle2,
  Clock,
  Crosshair,
  Pause,
  Play,
  RefreshCw,
  ShieldAlert,
  Users,
} from "lucide-react";
import { api } from "../api/client";
import { formatEta } from "../components/StatusBadge";

function KpiCard({ label, value, sub, icon: Icon, accent = "text-cyan-300" }) {
  return (
    <div className="rounded-lg border border-tactical-border bg-tactical-panel p-4">
      <div className="flex items-center justify-between">
        <span className="font-mono text-[10px] uppercase tracking-wider text-slate-400">
          {label}
        </span>
        <Icon className={`h-4 w-4 ${accent}`} />
      </div>
      <div className="mt-2 font-mono text-2xl font-bold text-slate-100">{value}</div>
      {sub && <div className="mt-1 font-mono text-[11px] text-slate-400">{sub}</div>}
    </div>
  );
}

const SEVERITY_STYLE = {
  HIGH: "border-red-500/40 bg-red-500/10 text-red-200",
  MEDIUM: "border-amber-500/40 bg-amber-500/10 text-amber-200",
  LOW: "border-cyan-500/40 bg-cyan-500/10 text-cyan-200",
};

export function DashboardPage({ onCoverageCountChange }) {
  const navigate = useNavigate();
  const [overview, setOverview] = useState(null);
  const [loading, setLoading] = useState(true);
  const [busyId, setBusyId] = useState("");
  const [errorMsg, setErrorMsg] = useState("");

  const load = useCallback(async () => {
    try {
      setErrorMsg("");
      const data = await api.getDashboardOverview();
      setOverview(data);
      if (onCoverageCountChange) {
        onCoverageCountChange(data?.coverage?.uncovered_beats || 0);
      }
    } catch (err) {
      setErrorMsg(err.message || "Failed to load dashboard overview.");
    } finally {
      setLoading(false);
    }
  }, [onCoverageCountChange]);

  useEffect(() => {
    load();
    const timer = setInterval(() => {
      if (!document.hidden) load();
    }, 10000);
    return () => clearInterval(timer);
  }, [load]);

  async function handleStatus(opId, status) {
    setBusyId(opId);
    try {
      await api.updateOperationStatus(opId, status);
      await load();
    } catch (err) {
      setErrorMsg(err.message);
    } finally {
      setBusyId("");
    }
  }

  async function handleQuickShift(task) {
    if (!task.beat_id || !task.recommended_unit_id) return;
    setBusyId(task.id);
    try {
      await api.assignReserve(task.beat_id, task.recommended_unit_id, task.operation_id || null);
      await load();
    } catch (err) {
      setErrorMsg(err.message);
    } finally {
      setBusyId("");
    }
  }

  if (loading && !overview) {
    return (
      <div className="flex h-96 items-center justify-center font-mono text-xs text-cyan-300">
        Loading Control Room Overview...
      </div>
    );
  }

  const fleet = overview?.fleet || {};
  const cov = overview?.coverage || {};
  const activeOps = overview?.active_operations || [];
  const recentOps = overview?.recent_operations || [];
  const tasks = overview?.tasks || [];

  return (
    <div className="mx-auto max-w-[1440px] space-y-5 p-5">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="text-lg font-bold tracking-tight text-slate-100">
            Command Overview Dashboard
          </h1>
          <p className="font-mono text-[11px] text-slate-400">
            Live convergence operations, patrol coverage health, and control room task queue
          </p>
        </div>
        <div className="flex items-center gap-2">
          <button
            type="button"
            onClick={load}
            className="flex items-center gap-1.5 rounded-md border border-tactical-border bg-tactical-panel px-3 py-1.5 text-xs text-slate-200 hover:border-cyan-500/50"
          >
            <RefreshCw className="h-3.5 w-3.5" />
            Refresh
          </button>
          <button
            type="button"
            onClick={() => navigate("/map")}
            className="flex items-center gap-1.5 rounded-md bg-cyan-500 px-3 py-1.5 text-xs font-bold text-slate-950 hover:bg-cyan-400"
          >
            <Crosshair className="h-3.5 w-3.5" />
            New / Tactical Operation
          </button>
        </div>
      </div>

      {errorMsg && (
        <div className="rounded-md border border-red-500/40 bg-red-500/10 px-4 py-2 text-xs text-red-300">
          {errorMsg}
        </div>
      )}

      {/* KPI Strip */}
      <div className="grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <KpiCard
          label="Ongoing Operations"
          value={activeOps.length}
          sub={`Traffic: ${overview?.traffic_source_label || "SIMULATED"}`}
          icon={Activity}
          accent="text-amber-300"
        />
        <KpiCard
          label="City Beat Coverage"
          value={`${cov.coverage_pct ?? 100}%`}
          sub={`${cov.covered_beats ?? 0} / ${cov.total_beats ?? 0} beats covered`}
          icon={ShieldAlert}
          accent={(cov.uncovered_beats || 0) > 0 ? "text-red-400" : "text-emerald-400"}
        />
        <KpiCard
          label="Fleet Status"
          value={`${fleet.patrolling ?? 0} / ${fleet.total ?? 0}`}
          sub={`${fleet.on_operation ?? 0} on op • ${fleet.reserve ?? 0} reserve • ${fleet.offline ?? 0} offline`}
          icon={Users}
          accent="text-cyan-300"
        />
        <KpiCard
          label="Open Tasks / Alerts"
          value={overview?.total_tasks_count ?? tasks.length}
          sub={`${tasks.filter((t) => t.severity === "HIGH").length} high priority shown`}
          icon={AlertTriangle}
          accent={tasks.some((t) => t.severity === "HIGH") ? "text-red-400" : "text-slate-400"}
        />
      </div>

      {/* Main Two-Column Grid */}
      <div className="grid grid-cols-1 gap-5 lg:grid-cols-12">
        {/* Ongoing Operations */}
        <section className="space-y-3 rounded-lg border border-tactical-border bg-tactical-panel p-4 lg:col-span-7">
          <div className="flex items-center justify-between">
            <h2 className="font-mono text-xs font-bold uppercase tracking-wider text-slate-200">
              Ongoing Operations ({activeOps.length})
            </h2>
            <button
              type="button"
              onClick={() => navigate("/operations")}
              className="font-mono text-[11px] text-cyan-400 hover:text-cyan-300"
            >
              View All →
            </button>
          </div>

          {activeOps.length === 0 ? (
            <div className="rounded-md border border-dashed border-tactical-border bg-tactical-bg/50 px-4 py-8 text-center">
              <p className="font-mono text-xs text-slate-400">
                No active convergence operations. All patrol beats are on routine duty.
              </p>
              <button
                type="button"
                onClick={() => navigate("/map")}
                className="mt-3 rounded-md border border-cyan-500/40 bg-cyan-500/10 px-3 py-1.5 font-mono text-xs text-cyan-300 hover:bg-cyan-500/20"
              >
                Launch Operation on Tactical Map
              </button>
            </div>
          ) : (
            <div className="space-y-3">
              {activeOps.map((op) => {
                const total = op.summary?.total_assigned || 0;
                const arrived = op.summary?.arrived || 0;
                const pct = total ? Math.round((arrived / total) * 100) : 0;
                return (
                  <div
                    key={op.id}
                    className="rounded-lg border border-tactical-border bg-tactical-bg/70 p-3.5"
                  >
                    <div className="flex flex-wrap items-start justify-between gap-2">
                      <div>
                        <div className="flex items-center gap-2">
                          <span className="text-sm font-semibold text-slate-100">{op.title}</span>
                          <span
                            className={`rounded border px-1.5 py-0.5 font-mono text-[10px] font-bold ${
                              op.status === "ACTIVE"
                                ? "border-emerald-500/40 bg-emerald-500/15 text-emerald-300"
                                : "border-amber-500/40 bg-amber-500/15 text-amber-300"
                            }`}
                          >
                            {op.status}
                          </span>
                        </div>
                        <div className="mt-1 flex flex-wrap items-center gap-3 font-mono text-[11px] text-slate-400">
                          <span className="flex items-center gap-1">
                            <Clock className="h-3 w-3" /> {formatEta(op.remaining_s)} left
                          </span>
                          <span>{op.summary?.summary_text}</span>
                        </div>
                      </div>

                      <div className="flex items-center gap-1.5">
                        <button
                          type="button"
                          disabled={busyId === op.id}
                          onClick={() =>
                            handleStatus(op.id, op.status === "ACTIVE" ? "PAUSED" : "ACTIVE")
                          }
                          className="rounded border border-tactical-border bg-tactical-panel p-1.5 text-slate-300 hover:border-amber-500/40 hover:text-amber-300"
                          title={op.status === "ACTIVE" ? "Pause Operation" : "Resume Operation"}
                        >
                          {op.status === "ACTIVE" ? (
                            <Pause className="h-3.5 w-3.5" />
                          ) : (
                            <Play className="h-3.5 w-3.5" />
                          )}
                        </button>
                        <button
                          type="button"
                          disabled={busyId === op.id}
                          onClick={() => handleStatus(op.id, "COMPLETED")}
                          className="rounded border border-tactical-border bg-tactical-panel px-2 py-1 font-mono text-[10px] text-emerald-300 hover:border-emerald-500/50"
                        >
                          Complete
                        </button>
                        <button
                          type="button"
                          onClick={() => navigate(`/operations/${op.id}`)}
                          className="flex items-center gap-1 rounded bg-cyan-500/20 px-2.5 py-1 font-mono text-[10px] font-semibold text-cyan-200 hover:bg-cyan-500/30"
                        >
                          Map <ArrowRight className="h-3 w-3" />
                        </button>
                      </div>
                    </div>

                    <div className="mt-3">
                      <div className="mb-1 flex justify-between font-mono text-[10px] text-slate-400">
                        <span>Convergence Progress</span>
                        <span>{pct}% ({arrived}/{total})</span>
                      </div>
                      <div className="h-1.5 w-full overflow-hidden rounded-full bg-tactical-border">
                        <div
                          className="h-full rounded-full bg-emerald-400 transition-all"
                          style={{ width: `${pct}%` }}
                        />
                      </div>
                    </div>
                  </div>
                );
              })}
            </div>
          )}
        </section>

        {/* Actionable Tasks & Alerts Queue */}
        <section className="space-y-3 rounded-lg border border-tactical-border bg-tactical-panel p-4 lg:col-span-5">
          <h2 className="font-mono text-xs font-bold uppercase tracking-wider text-slate-200">
            Tasks & Alerts Queue ({overview?.total_tasks_count ?? tasks.length}
            {(overview?.total_tasks_count ?? tasks.length) > tasks.length ? `, showing top ${tasks.length}` : ""})
          </h2>

          {tasks.length === 0 ? (
            <div className="flex flex-col items-center justify-center rounded-md border border-dashed border-tactical-border bg-tactical-bg/50 px-4 py-8 text-center">
              <CheckCircle2 className="mb-2 h-6 w-6 text-emerald-400" />
              <p className="font-mono text-xs text-slate-400">
                All clear. No coverage holes, stragglers, or pending alerts.
              </p>
            </div>
          ) : (
            <div className="max-h-[380px] space-y-2 overflow-y-auto pr-1">
              {tasks.map((task) => (
                <div
                  key={task.id}
                  className={`rounded-md border px-3 py-2.5 text-xs ${
                    SEVERITY_STYLE[task.severity] || SEVERITY_STYLE.LOW
                  }`}
                >
                  <div className="flex items-start justify-between gap-2">
                    <div className="min-w-0">
                      <div className="font-mono text-[10px] font-bold uppercase tracking-wider opacity-80">
                        {task.type.replace(/_/g, " ")} • {task.zone_id}
                      </div>
                      <div className="mt-0.5 font-semibold text-slate-100">{task.title}</div>
                      <div className="mt-0.5 text-[11px] opacity-85">{task.detail}</div>
                    </div>
                    {task.type === "COVERAGE_VACUUM" && task.recommended_unit_id ? (
                      <button
                        type="button"
                        disabled={busyId === task.id}
                        onClick={() => handleQuickShift(task)}
                        className="shrink-0 rounded border border-red-300/40 bg-red-500/20 px-2 py-1 font-mono text-[10px] font-bold text-white hover:bg-red-500/35"
                      >
                        Shift {task.recommended_callsign}
                      </button>
                    ) : task.operation_id ? (
                      <button
                        type="button"
                        onClick={() => navigate(`/operations/${task.operation_id}`)}
                        className="shrink-0 rounded border border-slate-400/30 bg-slate-900/50 px-2 py-1 font-mono text-[10px] text-slate-100 hover:bg-slate-800"
                      >
                        Open
                      </button>
                    ) : null}
                  </div>
                </div>
              ))}
            </div>
          )}
        </section>
      </div>

      {/* Zone Coverage Breakdown */}
      <section className="space-y-3 rounded-lg border border-tactical-border bg-tactical-panel p-4">
        <h2 className="font-mono text-xs font-bold uppercase tracking-wider text-slate-200">
          Zone Coverage Health
        </h2>
        <div className="grid grid-cols-1 gap-3 md:grid-cols-2 lg:grid-cols-5">
          {(cov.zones || []).map((z) => {
            const danger = z.uncovered_beats > 0;
            return (
              <div
                key={z.zone_id}
                className={`rounded-md border p-3 ${
                  danger
                    ? "border-red-500/40 bg-red-500/5"
                    : "border-tactical-border bg-tactical-bg/60"
                }`}
              >
                <div className="flex items-center justify-between">
                  <span className="font-mono text-[11px] font-bold text-slate-100">
                    {z.zone_id}
                  </span>
                  <span
                    className={`font-mono text-xs font-bold ${
                      danger ? "text-red-300" : "text-emerald-300"
                    }`}
                  >
                    {z.coverage_pct}%
                  </span>
                </div>
                <div className="mt-1 truncate text-[10px] text-slate-400">{z.zone_name}</div>
                <div className="mt-2 h-1.5 w-full overflow-hidden rounded-full bg-tactical-border">
                  <div
                    className={`h-full rounded-full ${danger ? "bg-red-400" : "bg-emerald-400"}`}
                    style={{ width: `${z.coverage_pct}%` }}
                  />
                </div>
                <div className="mt-2 flex justify-between font-mono text-[10px] text-slate-400">
                  <span>Beats: {z.covered_beats}/{z.total_beats}</span>
                  <span>Res: {z.reserve_units}</span>
                </div>
              </div>
            );
          })}
        </div>
      </section>

      {/* Recent Completed / Cancelled Operations */}
      {recentOps.length > 0 && (
        <section className="space-y-3 rounded-lg border border-tactical-border bg-tactical-panel p-4">
          <h2 className="font-mono text-xs font-bold uppercase tracking-wider text-slate-200">
            Recent Completed / Closed Operations
          </h2>
          <div className="overflow-x-auto">
            <table className="w-full text-left text-xs">
              <thead>
                <tr className="border-b border-tactical-border font-mono text-[10px] uppercase text-slate-400">
                  <th className="py-2 pr-3">Operation</th>
                  <th className="py-2 pr-3">Status</th>
                  <th className="py-2 pr-3">Arrived</th>
                  <th className="py-2 pr-3">Profile</th>
                  <th className="py-2">Action</th>
                </tr>
              </thead>
              <tbody>
                {recentOps.map((op) => (
                  <tr key={op.id} className="border-b border-tactical-border/50 text-slate-300">
                    <td className="py-2 pr-3 font-medium text-slate-100">{op.title}</td>
                    <td className="py-2 pr-3 font-mono text-[10px]">{op.status}</td>
                    <td className="py-2 pr-3 font-mono text-[11px]">
                      {op.summary?.arrived}/{op.summary?.total_assigned}
                    </td>
                    <td className="py-2 pr-3 font-mono text-[11px] uppercase">{op.routing_profile}</td>
                    <td className="py-2">
                      <button
                        type="button"
                        onClick={() => navigate(`/operations/${op.id}`)}
                        className="font-mono text-[11px] text-cyan-400 hover:underline"
                      >
                        Inspect
                      </button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>
      )}
    </div>
  );
}
