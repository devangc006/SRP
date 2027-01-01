import React from "react";
import { NavLink, Outlet } from "react-router-dom";
import {
  AlertTriangle,
  Crosshair,
  LayoutDashboard,
  ListChecks,
  LogOut,
  Radar,
  Shield,
  UserCircle,
} from "lucide-react";

function NavItem({ to, icon: Icon, label, badge }) {
  return (
    <NavLink
      to={to}
      className={({ isActive }) =>
        `flex items-center justify-between rounded-lg px-3 py-2 text-xs font-medium transition ${
          isActive
            ? "border border-cyan-500/40 bg-cyan-500/15 text-cyan-200"
            : "border border-transparent text-slate-400 hover:bg-tactical-panel hover:text-slate-100"
        }`
      }
    >
      <span className="flex items-center gap-2.5">
        <Icon className="h-4 w-4 shrink-0" />
        <span>{label}</span>
      </span>
      {badge > 0 && (
        <span className="rounded-full border border-red-500/50 bg-red-500/20 px-1.5 py-0.5 font-mono text-[10px] font-bold text-red-300">
          {badge}
        </span>
      )}
    </NavLink>
  );
}

export function PortalShell({ user, onLogout, uncoveredCount = 0 }) {
  const isAdmin = user?.role === "ADMIN";
  const scopeLabel =
    user?.scope === "CITY_WIDE"
      ? "ALL ZONES"
      : user?.zone_id || "ASSIGNED ZONE";

  return (
    <div className="flex min-h-screen bg-tactical-bg text-slate-100">
      {/* Sidebar */}
      <aside className="sticky top-0 flex h-screen w-60 shrink-0 flex-col border-r border-tactical-border bg-tactical-surface">
        <div className="flex items-center gap-2.5 border-b border-tactical-border px-4 py-4">
          <div className="flex h-9 w-9 items-center justify-center rounded-lg border border-cyan-500/40 bg-cyan-500/10 text-cyan-300">
            <Shield className="h-5 w-5" />
          </div>
          <div className="min-w-0">
            <div className="truncate text-xs font-bold uppercase tracking-wider text-slate-100">
              Kochi Police
            </div>
            <div className="truncate font-mono text-[10px] text-cyan-400">
              Command Portal
            </div>
          </div>
        </div>

        <nav className="flex-1 space-y-1 p-3">
          <div className="px-3 pb-1 pt-2 font-mono text-[10px] uppercase tracking-wider text-slate-500">
            {isAdmin ? "Control Room" : "Station Command"}
          </div>
          {isAdmin ? (
            <>
              <NavItem to="/dashboard" icon={LayoutDashboard} label="Dashboard" badge={uncoveredCount} />
              <NavItem to="/operations" icon={ListChecks} label="Operations" />
              <NavItem to="/map" icon={Crosshair} label="Tactical Map" />
              <NavItem to="/station" icon={Radar} label="Patrol Monitor" />
            </>
          ) : (
            <>
              <NavItem to="/station" icon={Radar} label="Station Patrol" badge={uncoveredCount} />
              <NavItem to="/operations" icon={ListChecks} label="Operations" />
            </>
          )}

          <div className="px-3 pb-1 pt-4 font-mono text-[10px] uppercase tracking-wider text-slate-500">
            Account
          </div>
          <NavItem to="/profile" icon={UserCircle} label="Profile & Readiness" />
        </nav>

        <div className="border-t border-tactical-border p-3">
          <div className="mb-2 rounded-lg border border-tactical-border bg-tactical-panel px-3 py-2">
            <div className="flex items-center justify-between gap-2">
              <span className="truncate font-mono text-xs font-bold text-slate-100">
                {user?.callsign || user?.badge_no}
              </span>
              <span
                className={`rounded px-1.5 py-0.5 font-mono text-[9px] font-bold ${
                  isAdmin
                    ? "bg-cyan-500/20 text-cyan-300"
                    : "bg-amber-500/20 text-amber-300"
                }`}
              >
                {user?.role}
              </span>
            </div>
            <div className="mt-0.5 truncate font-mono text-[10px] text-slate-400">
              {user?.rank} • {scopeLabel}
            </div>
          </div>

          <button
            type="button"
            onClick={onLogout}
            className="flex w-full items-center justify-center gap-2 rounded-md border border-tactical-border bg-tactical-bg px-3 py-1.5 text-xs text-slate-300 transition hover:border-red-500/50 hover:text-red-300"
          >
            <LogOut className="h-3.5 w-3.5" />
            Sign Out
          </button>
        </div>
      </aside>

      {/* Main Content */}
      <div className="flex min-w-0 flex-1 flex-col">
        {uncoveredCount > 0 && (
          <div className="flex items-center justify-between border-b border-red-500/40 bg-red-500/10 px-5 py-2 text-xs text-red-200">
            <span className="flex items-center gap-2 font-mono">
              <AlertTriangle className="h-4 w-4 text-red-400" />
              <strong>COVERAGE VACUUM:</strong> {uncoveredCount} patrol beat{uncoveredCount > 1 ? "s are" : " is"} temporarily unguarded.
            </span>
            {isAdmin && (
              <NavLink
                to="/map"
                className="rounded border border-red-400/50 bg-red-500/20 px-2.5 py-0.5 font-mono text-[11px] font-semibold text-red-100 hover:bg-red-500/30"
              >
                Review & Shift Reserve →
              </NavLink>
            )}
          </div>
        )}
        <main className="min-w-0 flex-1">
          <Outlet />
        </main>
      </div>
    </div>
  );
}
