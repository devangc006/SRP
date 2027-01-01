import React, { useEffect, useState } from "react";
import {
  BadgeCheck,
  Bell,
  KeyRound,
  LogOut,
  MapPin,
  RefreshCw,
  Shield,
  UserCircle,
} from "lucide-react";
import { api } from "../api/client";
import { DutyStatusBadge } from "../components/StatusBadge";

function InfoRow({ label, value }) {
  return (
    <div className="flex items-center justify-between border-b border-tactical-border/60 py-2.5 text-xs last:border-b-0">
      <span className="font-mono text-[11px] uppercase text-slate-400">{label}</span>
      <span className="font-mono font-medium text-slate-100">{value || "--"}</span>
    </div>
  );
}

export function ProfilePage({ user: initialUser, onLogout, onUserUpdated }) {
  const [profile, setProfile] = useState(initialUser);
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState("");
  const [errorMsg, setErrorMsg] = useState("");

  async function refreshProfile() {
    setBusy(true);
    setErrorMsg("");
    try {
      const res = await api.me();
      if (res?.unit) {
        setProfile(res.unit);
        if (onUserUpdated) onUserUpdated(res.unit);
      }
    } catch (err) {
      setErrorMsg(err.message);
    } finally {
      setBusy(false);
    }
  }

  useEffect(() => {
    refreshProfile();
  }, []);

  async function handleDutyUpdate(nextStatus) {
    if (!profile?.unit_id) return;
    setBusy(true);
    setMsg("");
    setErrorMsg("");
    try {
      await api.updateDutyStatus(profile.unit_id, nextStatus);
      await refreshProfile();
      setMsg(`Duty status updated to ${nextStatus}.`);
    } catch (err) {
      setErrorMsg(err.message);
    } finally {
      setBusy(false);
    }
  }

  const isAdmin = profile?.role === "ADMIN";
  const permissions = isAdmin
    ? [
        "Full city-wide tactical visibility",
        "Create, relocate, pause & complete operations",
        "Shift reserve units to resolve coverage vacuums",
        "Override traffic presets & simulator controls",
      ]
    : [
        profile?.scope === "CITY_WIDE"
          ? "City-wide supervisory patrol visibility"
          : `Zone-scoped patrol visibility (${profile?.zone_id})`,
        "Filter live forces by station and patrol beat",
        "Update patrol / reserve / off-duty status in scope",
        "Read-only visibility into convergence operations",
      ];

  return (
    <div className="mx-auto max-w-5xl space-y-5 p-5">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="flex items-center gap-2 text-lg font-bold tracking-tight text-slate-100">
            <UserCircle className="h-5 w-5 text-cyan-400" />
            Profile & Operational Readiness
          </h1>
          <p className="font-mono text-[11px] text-slate-400">
            Account identity, jurisdiction scope, device readiness, and session controls
          </p>
        </div>
        <button
          type="button"
          disabled={busy}
          onClick={refreshProfile}
          className="flex items-center gap-1.5 rounded-md border border-tactical-border bg-tactical-panel px-3 py-1.5 text-xs text-slate-200 hover:border-cyan-500/50"
        >
          <RefreshCw className={`h-3.5 w-3.5 ${busy ? "animate-spin" : ""}`} /> Refresh
        </button>
      </div>

      {msg && (
        <div className="rounded-md border border-emerald-500/40 bg-emerald-500/10 px-4 py-2 text-xs text-emerald-300">
          {msg}
        </div>
      )}
      {errorMsg && (
        <div className="rounded-md border border-red-500/40 bg-red-500/10 px-4 py-2 text-xs text-red-300">
          {errorMsg}
        </div>
      )}

      <div className="grid grid-cols-1 gap-5 md:grid-cols-2">
        {/* Identity Card */}
        <section className="rounded-lg border border-tactical-border bg-tactical-panel p-5">
          <div className="mb-4 flex items-center gap-3">
            <div className="flex h-12 w-12 items-center justify-center rounded-xl border border-cyan-500/40 bg-cyan-500/10 text-cyan-300">
              <Shield className="h-6 w-6" />
            </div>
            <div>
              <div className="font-mono text-base font-bold text-slate-100">
                {profile?.callsign || profile?.badge_no}
              </div>
              <div className="flex items-center gap-2">
                <span className="font-mono text-xs text-slate-400">{profile?.rank}</span>
                <DutyStatusBadge dutyStatus={profile?.duty_status} />
              </div>
            </div>
          </div>

          <InfoRow label="Badge No" value={profile?.badge_no} />
          <InfoRow label="Portal Role" value={profile?.role} />
          <InfoRow label="Command Scope" value={profile?.scope} />
          <InfoRow label="Station" value={profile?.station_id} />
          <InfoRow label="Zone" value={profile?.zone_name ? `${profile.zone_id}` : profile?.zone_id} />
          <InfoRow label="Home Beat" value={profile?.beat_name || profile?.beat_id} />
          <InfoRow label="Shift" value={profile?.shift_label || "DAY"} />
        </section>

        {/* Readiness & Session Card */}
        <div className="space-y-5">
          <section className="rounded-lg border border-tactical-border bg-tactical-panel p-5">
            <h2 className="mb-3 font-mono text-xs font-bold uppercase tracking-wider text-slate-200">
              Operational Readiness
            </h2>
            <div className="space-y-2.5 text-xs">
              <div className="flex items-center justify-between rounded-md border border-tactical-border bg-tactical-bg/60 px-3 py-2">
                <span className="flex items-center gap-2 text-slate-300">
                  <KeyRound className="h-4 w-4 text-cyan-400" />
                  ECC P-256 Device Key
                </span>
                <span
                  className={`font-mono text-[11px] font-bold ${
                    profile?.public_key_registered ? "text-emerald-300" : "text-slate-400"
                  }`}
                >
                  {profile?.public_key_registered ? "REGISTERED" : "NOT SET"}
                </span>
              </div>

              <div className="flex items-center justify-between rounded-md border border-tactical-border bg-tactical-bg/60 px-3 py-2">
                <span className="flex items-center gap-2 text-slate-300">
                  <Bell className="h-4 w-4 text-amber-400" />
                  FCM Dispatch Alerts
                </span>
                <span
                  className={`font-mono text-[11px] font-bold ${
                    profile?.fcm_registered ? "text-emerald-300" : "text-slate-400"
                  }`}
                >
                  {profile?.fcm_registered ? "ENABLED" : "NOT SET"}
                </span>
              </div>

              <div className="flex items-center justify-between rounded-md border border-tactical-border bg-tactical-bg/60 px-3 py-2">
                <span className="flex items-center gap-2 text-slate-300">
                  <MapPin className="h-4 w-4 text-emerald-400" />
                  Last Telemetry Fix
                </span>
                <span className="font-mono text-[11px] text-slate-300">
                  {profile?.last_seen ? new Date(profile.last_seen).toLocaleString() : "N/A"}
                </span>
              </div>
            </div>

            {!profile?.active_operation_id && (
              <div className="mt-4">
                <label className="mb-1.5 block font-mono text-[10px] uppercase text-slate-400">
                  Update My Duty Status
                </label>
                <div className="flex gap-2">
                  {["PATROLLING", "RESERVE", "OFF_DUTY"].map((st) => (
                    <button
                      key={st}
                      type="button"
                      disabled={busy}
                      onClick={() => handleDutyUpdate(st)}
                      className={`flex-1 rounded-md border px-2 py-1.5 font-mono text-[10px] font-bold transition ${
                        profile?.duty_status === st
                          ? "border-cyan-500/50 bg-cyan-500/20 text-cyan-200"
                          : "border-tactical-border bg-tactical-bg text-slate-400 hover:text-slate-100"
                      }`}
                    >
                      {st.replace("_", " ")}
                    </button>
                  ))}
                </div>
              </div>
            )}
          </section>

          <section className="rounded-lg border border-tactical-border bg-tactical-panel p-5">
            <h2 className="mb-3 font-mono text-xs font-bold uppercase tracking-wider text-slate-200">
              Portal Access & Permissions
            </h2>
            <ul className="space-y-1.5 text-xs text-slate-300">
              {permissions.map((p) => (
                <li key={p} className="flex items-center gap-2">
                  <BadgeCheck className="h-3.5 w-3.5 shrink-0 text-emerald-400" />
                  <span>{p}</span>
                </li>
              ))}
            </ul>

            <button
              type="button"
              onClick={onLogout}
              className="mt-5 flex w-full items-center justify-center gap-2 rounded-md border border-red-500/40 bg-red-500/10 py-2 text-xs font-semibold text-red-300 transition hover:bg-red-500/20"
            >
              <LogOut className="h-4 w-4" />
              Sign Out of Session
            </button>
          </section>
        </div>
      </div>
    </div>
  );
}
