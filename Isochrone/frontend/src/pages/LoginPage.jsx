import React, { useState } from "react";
import { Lock, Shield, UserCheck } from "lucide-react";
import { api, authStorage } from "../api/client";

export function LoginPage({ onAuthenticated }) {
  const [badgeNo, setBadgeNo] = useState("");
  const [password, setPassword] = useState("");
  const [errorMsg, setErrorMsg] = useState("");
  const [loading, setLoading] = useState(false);

  async function handleSubmit(e) {
    e.preventDefault();
    if (!badgeNo.trim() || !password) {
      setErrorMsg("Enter your Control Room Badge No and password.");
      return;
    }
    setLoading(true);
    setErrorMsg("");
    try {
      const session = await api.loginWeb(badgeNo, password);
      const role = session?.unit?.role;
      if (role !== "ADMIN" && role !== "SUPERVISOR") {
        throw new Error(
          "Only Control Room Admin and Supervisory officers (SI/CI/ACP/DCP) may access the PC Web Portal."
        );
      }
      authStorage.save(session);
      onAuthenticated(session.unit);
    } catch (err) {
      setErrorMsg(err.message || "Sign in failed.");
    } finally {
      setLoading(false);
    }
  }

  return (
    <div className="flex min-h-screen items-center justify-center bg-tactical-bg px-4 text-slate-100">
      <div className="w-full max-w-md rounded-xl border border-tactical-border bg-tactical-panel p-8 shadow-2xl">
        <div className="mb-6 flex flex-col items-center text-center">
          <div className="mb-4 flex h-14 w-14 items-center justify-center rounded-xl border border-cyan-500/40 bg-cyan-500/10 text-cyan-300">
            <Shield className="h-8 w-8" />
          </div>
          <h1 className="text-lg font-bold uppercase tracking-wider text-slate-100">
            Kochi City Police
          </h1>
          <p className="mt-1 text-xs font-mono text-slate-400">
            Command Portal • Control Room & Station Supervisory Console
          </p>
        </div>

        <form onSubmit={handleSubmit} className="space-y-4">
          <div>
            <label className="mb-1 block text-xs font-medium text-slate-300">
              Badge No
            </label>
            <div className="relative">
              <UserCheck className="pointer-events-none absolute left-3 top-2.5 h-4 w-4 text-slate-500" />
              <input
                type="text"
                autoComplete="username"
                placeholder="KCH-CMD-00"
                value={badgeNo}
                onChange={(e) => setBadgeNo(e.target.value.toUpperCase())}
                className="w-full rounded-md border border-tactical-border bg-tactical-bg py-2 pl-9 pr-3 font-mono text-sm text-slate-100 placeholder-slate-600 focus:border-cyan-500 focus:outline-none"
              />
            </div>
          </div>

          <div>
            <label className="mb-1 block text-xs font-medium text-slate-300">
              Password
            </label>
            <div className="relative">
              <Lock className="pointer-events-none absolute left-3 top-2.5 h-4 w-4 text-slate-500" />
              <input
                type="password"
                autoComplete="current-password"
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                className="w-full rounded-md border border-tactical-border bg-tactical-bg py-2 pl-9 pr-3 text-sm text-slate-100 focus:border-cyan-500 focus:outline-none"
              />
            </div>
          </div>

          {errorMsg && (
            <div className="rounded-md border border-red-500/40 bg-red-500/10 px-3 py-2 text-xs text-red-300">
              {errorMsg}
            </div>
          )}

          <button
            type="submit"
            disabled={loading}
            className="w-full rounded-md bg-cyan-500 py-2.5 text-sm font-bold text-slate-950 transition hover:bg-cyan-400 disabled:cursor-not-allowed disabled:opacity-60"
          >
            {loading ? "Signing in..." : "Sign In to Command Console"}
          </button>
        </form>

        <p className="mt-6 text-center text-[11px] leading-relaxed text-slate-500">
          Authorized Control Room Admin & Station Officer (SI/CI/ACP/DCP) access.
          <br />
          Field officers (CPO/SCPO/ASI) sign in using the Kochi Police mobile app.
        </p>
      </div>
    </div>
  );
}
