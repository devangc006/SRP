import React, { useEffect, useState } from "react";
import { BrowserRouter, Navigate, Route, Routes } from "react-router-dom";
import { api, authStorage } from "./api/client";
import { AdminDashboard } from "./pages/AdminDashboard";
import { LoginPage } from "./pages/LoginPage";

export function App() {
  const [user, setUser] = useState(null);
  const [checking, setChecking] = useState(true);

  useEffect(() => {
    let active = true;

    async function restore() {
      const token = authStorage.getToken();
      if (!token) {
        if (active) setChecking(false);
        return;
      }
      try {
        const res = await api.me();
        if (res?.unit?.role === "ADMIN") {
          if (active) setUser(res.unit);
        } else {
          authStorage.clear();
        }
      } catch (err) {
        const refresh = authStorage.getRefresh();
        if (err.status === 401 && refresh) {
          try {
            const refreshed = await api.refreshWebSession(refresh);
            if (refreshed?.unit?.role === "ADMIN") {
              authStorage.save(refreshed);
              if (active) setUser(refreshed.unit);
            } else {
              authStorage.clear();
            }
          } catch {
            authStorage.clear();
          }
        } else {
          authStorage.clear();
        }
      } finally {
        if (active) setChecking(false);
      }
    }

    function handleExpired() {
      setUser(null);
    }

    restore();
    window.addEventListener("kcp-auth-expired", handleExpired);
    return () => {
      active = false;
      window.removeEventListener("kcp-auth-expired", handleExpired);
    };
  }, []);

  function handleLogout() {
    authStorage.clear();
    setUser(null);
  }

  if (checking) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-tactical-bg font-mono text-xs text-cyan-300">
        Verifying Control Room session...
      </div>
    );
  }

  return (
    <BrowserRouter>
      <Routes>
        <Route
          path="/login"
          element={
            user ? (
              <Navigate to="/admin" replace />
            ) : (
              <LoginPage onAuthenticated={(u) => setUser(u)} />
            )
          }
        />
        <Route
          path="/admin"
          element={
            user ? (
              <AdminDashboard user={user} onLogout={handleLogout} />
            ) : (
              <Navigate to="/login" replace />
            )
          }
        />
        {/* Officers use the Android mobile app; PC Web is Control Room Admin only. */}
        <Route path="*" element={<Navigate to={user ? "/admin" : "/login"} replace />} />
      </Routes>
    </BrowserRouter>
  );
}

export default App;
