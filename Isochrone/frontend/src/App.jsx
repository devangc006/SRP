import React, { useEffect, useState } from "react";
import { BrowserRouter, Navigate, Route, Routes } from "react-router-dom";
import { api, authStorage } from "./api/client";
import { PortalShell } from "./components/PortalShell";
import { AdminDashboard } from "./pages/AdminDashboard";
import { DashboardPage } from "./pages/DashboardPage";
import { LoginPage } from "./pages/LoginPage";
import { OperationsPage } from "./pages/OperationsPage";
import { ProfilePage } from "./pages/ProfilePage";
import { StationOverviewPage } from "./pages/StationOverviewPage";

function isWebRole(role) {
  return role === "ADMIN" || role === "SUPERVISOR";
}

function defaultHome(user) {
  return user?.role === "ADMIN" ? "/dashboard" : "/station";
}

export function App() {
  const [user, setUser] = useState(null);
  const [checking, setChecking] = useState(true);
  const [uncoveredCount, setUncoveredCount] = useState(0);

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
        if (isWebRole(res?.unit?.role)) {
          if (active) setUser(res.unit);
        } else {
          authStorage.clear();
        }
      } catch (err) {
        const refresh = authStorage.getRefresh();
        if (err.status === 401 && refresh) {
          try {
            const refreshed = await api.refreshWebSession(refresh);
            if (isWebRole(refreshed?.unit?.role)) {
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
    setUncoveredCount(0);
  }

  if (checking) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-tactical-bg font-mono text-xs text-cyan-300">
        Verifying Command Portal session...
      </div>
    );
  }

  const isAdmin = user?.role === "ADMIN";

  return (
    <BrowserRouter>
      <Routes>
        <Route
          path="/login"
          element={
            user ? (
              <Navigate to={defaultHome(user)} replace />
            ) : (
              <LoginPage onAuthenticated={(u) => setUser(u)} />
            )
          }
        />

        {user ? (
          <Route
            element={
              <PortalShell
                user={user}
                onLogout={handleLogout}
                uncoveredCount={uncoveredCount}
              />
            }
          >
            <Route
              path="/dashboard"
              element={
                isAdmin ? (
                  <DashboardPage onCoverageCountChange={setUncoveredCount} />
                ) : (
                  <Navigate to="/station" replace />
                )
              }
            />
            <Route
              path="/operations"
              element={<OperationsPage user={user} />}
            />
            <Route
              path="/operations/:opId"
              element={
                isAdmin ? (
                  <AdminDashboard onCoverageCountChange={setUncoveredCount} />
                ) : (
                  <Navigate to="/station" replace />
                )
              }
            />
            <Route
              path="/map"
              element={
                isAdmin ? (
                  <AdminDashboard onCoverageCountChange={setUncoveredCount} />
                ) : (
                  <Navigate to="/station" replace />
                )
              }
            />
            <Route
              path="/admin"
              element={<Navigate to={isAdmin ? "/dashboard" : "/station"} replace />}
            />
            <Route
              path="/station"
              element={
                <StationOverviewPage
                  user={user}
                  onCoverageCountChange={setUncoveredCount}
                />
              }
            />
            <Route
              path="/profile"
              element={
                <ProfilePage
                  user={user}
                  onLogout={handleLogout}
                  onUserUpdated={(u) => setUser(u)}
                />
              }
            />
            <Route path="*" element={<Navigate to={defaultHome(user)} replace />} />
          </Route>
        ) : (
          <Route path="*" element={<Navigate to="/login" replace />} />
        )}
      </Routes>
    </BrowserRouter>
  );
}

export default App;
