import React, { useEffect, useState } from "react";
import { useNavigate } from "react-router-dom";
import { ArrowRight, Crosshair, RefreshCw } from "lucide-react";
import { api } from "../api/client";

export function OperationsPage({ user }) {
  const navigate = useNavigate();
  const isAdmin = user?.role === "ADMIN";
  const [ops, setOps] = useState([]);
  const [filter, setFilter] = useState("ALL");
  const [loading, setLoading] = useState(true);
  const [errorMsg, setErrorMsg] = useState("");
  const [busyId, setBusyId] = useState("");

  async function load() {
    try {
      setErrorMsg("");
      const res = await api.getOperations(false);
      setOps(res.operations || []);
    } catch (err) {
      setErrorMsg(err.message);
    } finally {
      setLoading(false);
    }
  }

  useEffect(() => {
    load();
  }, []);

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

  const visible = ops.filter((o) => filter === "ALL" || o.status === filter);

  return (
    <div className="mx-auto max-w-[1440px] space-y-5 p-5">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="text-lg font-bold tracking-tight text-slate-100">
            Operations Directory
          </h1>
          <p className="font-mono text-[11px] text-slate-400">
            {isAdmin
              ? "Manage all active, paused, and completed convergence operations"
              : "Supervisory view of Kochi City convergence operations"}
          </p>
        </div>
        <div className="flex items-center gap-2">
          <button
            type="button"
            onClick={load}
            className="flex items-center gap-1.5 rounded-md border border-tactical-border bg-tactical-panel px-3 py-1.5 text-xs text-slate-200 hover:border-cyan-500/50"
          >
            <RefreshCw className="h-3.5 w-3.5" /> Refresh
          </button>
          {isAdmin && (
            <button
              type="button"
              onClick={() => navigate("/map")}
              className="flex items-center gap-1.5 rounded-md bg-cyan-500 px-3 py-1.5 text-xs font-bold text-slate-950 hover:bg-cyan-400"
            >
              <Crosshair className="h-3.5 w-3.5" /> Create Operation
            </button>
          )}
        </div>
      </div>

      <div className="flex flex-wrap gap-2">
        {["ALL", "ACTIVE", "PAUSED", "COMPLETED", "CANCELLED"].map((st) => (
          <button
            key={st}
            type="button"
            onClick={() => setFilter(st)}
            className={`rounded-md border px-3 py-1 font-mono text-[11px] font-semibold ${
              filter === st
                ? "border-cyan-500/50 bg-cyan-500/20 text-cyan-200"
                : "border-tactical-border bg-tactical-panel text-slate-400 hover:text-slate-200"
            }`}
          >
            {st}
          </button>
        ))}
      </div>

      {errorMsg && (
        <div className="rounded-md border border-red-500/40 bg-red-500/10 px-4 py-2 text-xs text-red-300">
          {errorMsg}
        </div>
      )}

      <div className="overflow-x-auto rounded-lg border border-tactical-border bg-tactical-panel">
        <table className="w-full text-left text-xs">
          <thead>
            <tr className="border-b border-tactical-border font-mono text-[10px] uppercase text-slate-400">
              <th className="px-4 py-3">ID</th>
              <th className="px-4 py-3">Title</th>
              <th className="px-4 py-3">Status</th>
              <th className="px-4 py-3">Profile</th>
              <th className="px-4 py-3">Traffic</th>
              <th className="px-4 py-3">Target</th>
              <th className="px-4 py-3 text-right">Actions</th>
            </tr>
          </thead>
          <tbody>
            {loading ? (
              <tr>
                <td colSpan={7} className="px-4 py-8 text-center font-mono text-slate-400">
                  Loading operations...
                </td>
              </tr>
            ) : visible.length === 0 ? (
              <tr>
                <td colSpan={7} className="px-4 py-8 text-center font-mono text-slate-400">
                  No operations match this filter.
                </td>
              </tr>
            ) : (
              visible.map((op) => (
                <tr key={op.id} className="border-b border-tactical-border/50 text-slate-200">
                  <td className="px-4 py-3 font-mono text-[11px] text-slate-400">{op.id}</td>
                  <td className="px-4 py-3 font-semibold text-slate-100">{op.title}</td>
                  <td className="px-4 py-3">
                    <span
                      className={`rounded border px-2 py-0.5 font-mono text-[10px] font-bold ${
                        op.status === "ACTIVE"
                          ? "border-emerald-500/40 bg-emerald-500/15 text-emerald-300"
                          : op.status === "PAUSED"
                            ? "border-amber-500/40 bg-amber-500/15 text-amber-300"
                            : "border-slate-500/40 bg-slate-500/15 text-slate-300"
                      }`}
                    >
                      {op.status}
                    </span>
                  </td>
                  <td className="px-4 py-3 font-mono uppercase">{op.routing_profile}</td>
                  <td className="px-4 py-3 font-mono text-[11px] text-slate-400">{op.traffic_mode}</td>
                  <td className="px-4 py-3 font-mono text-[11px] text-slate-400">
                    {Number(op.dest_lat).toFixed(4)}, {Number(op.dest_lon).toFixed(4)}
                  </td>
                  <td className="px-4 py-3 text-right">
                    <div className="inline-flex items-center gap-2">
                      {isAdmin && (op.status === "ACTIVE" || op.status === "PAUSED") && (
                        <>
                          <button
                            type="button"
                            disabled={busyId === op.id}
                            onClick={() =>
                              handleStatus(op.id, op.status === "ACTIVE" ? "PAUSED" : "ACTIVE")
                            }
                            className="rounded border border-tactical-border bg-tactical-bg px-2 py-1 font-mono text-[10px] text-amber-300 hover:border-amber-500/50"
                          >
                            {op.status === "ACTIVE" ? "Pause" : "Resume"}
                          </button>
                          <button
                            type="button"
                            disabled={busyId === op.id}
                            onClick={() => handleStatus(op.id, "COMPLETED")}
                            className="rounded border border-tactical-border bg-tactical-bg px-2 py-1 font-mono text-[10px] text-emerald-300 hover:border-emerald-500/50"
                          >
                            Complete
                          </button>
                        </>
                      )}
                      {isAdmin && (
                        <button
                          type="button"
                          onClick={() => navigate(`/operations/${op.id}`)}
                          className="inline-flex items-center gap-1 rounded bg-cyan-500/20 px-2.5 py-1 font-mono text-[10px] font-semibold text-cyan-200 hover:bg-cyan-500/30"
                        >
                          Open <ArrowRight className="h-3 w-3" />
                        </button>
                      )}
                    </div>
                  </td>
                </tr>
              ))
            )}
          </tbody>
        </table>
      </div>
    </div>
  );
}
