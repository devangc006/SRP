import React from "react";

export function getStatusColor(state, isStraggler, isOffline) {
  if (isOffline) return { hex: "#EF4444", badge: "bg-red-500/15 text-red-400 border-red-500/40", label: "OFFLINE" };
  if (isStraggler) return { hex: "#EF4444", badge: "bg-red-500/15 text-red-400 border-red-500/40", label: "STRAGGLER" };
  switch (state) {
    case "ARRIVED":
      return { hex: "#10B981", badge: "bg-emerald-500/15 text-emerald-400 border-emerald-500/40", label: "ARRIVED" };
    case "INSIDE_ISOCHRONE":
      return { hex: "#06B6D4", badge: "bg-cyan-500/15 text-cyan-300 border-cyan-500/40", label: "INSIDE_ISOCHRONE" };
    case "EN_ROUTE":
      return { hex: "#F59E0B", badge: "bg-amber-500/15 text-amber-300 border-amber-500/40", label: "EN_ROUTE" };
    case "ACKNOWLEDGED":
      return { hex: "#38BDF8", badge: "bg-sky-500/15 text-sky-300 border-sky-500/40", label: "ACKNOWLEDGED" };
    default:
      return { hex: "#94A3B8", badge: "bg-slate-500/15 text-slate-300 border-slate-500/40", label: state || "STANDBY" };
  }
}

export function formatEta(seconds) {
  if (seconds == null || Number.isNaN(seconds)) return "--";
  const s = Math.max(0, Math.round(seconds));
  const m = Math.floor(s / 60);
  const rem = s % 60;
  return `${m}m ${rem.toString().padStart(2, "0")}s`;
}

export function formatAge(ageSeconds) {
  if (ageSeconds == null) return "unknown";
  if (ageSeconds < 60) return `${Math.round(ageSeconds)}s ago`;
  return `${Math.floor(ageSeconds / 60)}m ${Math.round(ageSeconds % 60)}s ago`;
}

export function DutyStatusBadge({ dutyStatus }) {
  const ds = String(dutyStatus || "PATROLLING").toUpperCase();
  const map = {
    PATROLLING: { hex: "#10B981", badge: "bg-emerald-500/15 text-emerald-300 border-emerald-500/40", label: "PATROLLING" },
    ON_OPERATION: { hex: "#F59E0B", badge: "bg-amber-500/15 text-amber-300 border-amber-500/40", label: "ON OPERATION" },
    RESERVE: { hex: "#06B6D4", badge: "bg-cyan-500/15 text-cyan-300 border-cyan-500/40", label: "RESERVE" },
    OFF_DUTY: { hex: "#64748B", badge: "bg-slate-500/15 text-slate-400 border-slate-500/40", label: "OFF DUTY" },
  };
  const cfg = map[ds] || map.PATROLLING;
  return (
    <span className={`inline-flex items-center gap-1.5 rounded border px-2 py-0.5 text-[10px] font-mono font-semibold tracking-wide ${cfg.badge}`}>
      <span className="h-1.5 w-1.5 rounded-full" style={{ backgroundColor: cfg.hex }} />
      {cfg.label}
    </span>
  );
}

export function StatusBadge({ state, isStraggler, isOffline }) {
  const cfg = getStatusColor(state, isStraggler, isOffline);
  return (
    <span className={`inline-flex items-center gap-1.5 rounded border px-2 py-0.5 text-[11px] font-mono font-semibold tracking-wide ${cfg.badge}`}>
      <span className="h-1.5 w-1.5 rounded-full" style={{ backgroundColor: cfg.hex }} />
      {cfg.label}
    </span>
  );
}
