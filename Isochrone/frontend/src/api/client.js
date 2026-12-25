const API_BASE = (import.meta.env.VITE_API_BASE_URL || "http://localhost:8000").replace(/\/$/, "");
const WS_BASE = (import.meta.env.VITE_WS_BASE_URL || "ws://localhost:8000").replace(/\/$/, "");

const TOKEN_KEY = "kcp_web_access_token";
const REFRESH_KEY = "kcp_web_refresh_token";
const USER_KEY = "kcp_web_user";

export const authStorage = {
  getToken: () => localStorage.getItem(TOKEN_KEY) || "",
  getRefresh: () => localStorage.getItem(REFRESH_KEY) || "",
  getUser: () => {
    try {
      const raw = localStorage.getItem(USER_KEY);
      return raw ? JSON.parse(raw) : null;
    } catch {
      return null;
    }
  },
  save: (session) => {
    if (session?.access_token) localStorage.setItem(TOKEN_KEY, session.access_token);
    if (session?.refresh_token) localStorage.setItem(REFRESH_KEY, session.refresh_token);
    if (session?.unit) localStorage.setItem(USER_KEY, JSON.stringify(session.unit));
  },
  clear: () => {
    localStorage.removeItem(TOKEN_KEY);
    localStorage.removeItem(REFRESH_KEY);
    localStorage.removeItem(USER_KEY);
  },
};

export function wsUrl(path) {
  const token = authStorage.getToken();
  if (!token) return `${WS_BASE}${path}`;
  const sep = path.includes("?") ? "&" : "?";
  return `${WS_BASE}${path}${sep}token=${encodeURIComponent(token)}`;
}

async function request(path, options = {}, { allowUnauthorized = false } = {}) {
  const token = authStorage.getToken();
  const headers = {
    "Content-Type": "application/json",
    ...(token ? { Authorization: `Bearer ${token}` } : {}),
    ...(options.headers || {}),
  };
  const resp = await fetch(`${API_BASE}${path}`, {
    ...options,
    headers,
  });
  if (!resp.ok) {
    if (resp.status === 401 && !allowUnauthorized) {
      authStorage.clear();
      window.dispatchEvent(new Event("kcp-auth-expired"));
    }
    const text = await resp.text();
    let detail = text;
    try {
      const json = JSON.parse(text);
      detail = json.detail || text;
    } catch {
      // ignore
    }
    const err = new Error(detail || `HTTP ${resp.status}`);
    err.status = resp.status;
    throw err;
  }
  return resp.json();
}

export const api = {
  loginWeb: (badgeNo, password) =>
    request(
      "/api/v1/auth/login",
      {
        method: "POST",
        body: JSON.stringify({ badge_no: badgeNo.trim().toUpperCase(), password, client: "web" }),
      },
      { allowUnauthorized: true }
    ),
  refreshWebSession: (refreshToken) =>
    request(
      "/api/v1/auth/refresh",
      {
        method: "POST",
        body: JSON.stringify({ refresh_token: refreshToken, client: "web" }),
      },
      { allowUnauthorized: true }
    ),
  me: () => request("/api/v1/auth/me", {}, { allowUnauthorized: true }),
  getUnits: () => request("/api/v1/units"),
  getOperations: (activeOnly = false) => request(`/api/v1/operations?active_only=${activeOnly}`),
  getOperation: (opId, viewerRank = "Admin", viewerZoneId = "") => {
    const params = new URLSearchParams({ viewer_rank: viewerRank });
    if (viewerZoneId) params.set("viewer_zone_id", viewerZoneId);
    return request(`/api/v1/operations/${opId}?${params.toString()}`);
  },
  createOperation: (payload) =>
    request("/api/v1/operations", { method: "POST", body: JSON.stringify(payload) }),
  relocateOperation: (opId, payload) =>
    request(`/api/v1/operations/${opId}/relocate`, { method: "PUT", body: JSON.stringify(payload) }),
  recalculateOperation: (opId) =>
    request(`/api/v1/operations/${opId}/recalculate`, { method: "POST" }),
  getTraffic: () => request("/api/v1/traffic"),
  setTrafficMode: (mode, preset) =>
    request("/api/v1/traffic/mode", { method: "POST", body: JSON.stringify({ mode, preset }) }),
  setCorridorCongestion: (corridorId, congestionFactor) =>
    request("/api/v1/traffic/corridor", {
      method: "POST",
      body: JSON.stringify({ corridor_id: corridorId, congestion_factor: congestionFactor }),
    }),
  getSimulator: () => request("/api/v1/simulator"),
  controlSimulator: (payload) =>
    request("/api/v1/simulator/control", { method: "POST", body: JSON.stringify(payload) }),
};
