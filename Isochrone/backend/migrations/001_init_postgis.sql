-- ==============================================================================
-- Migration 001: Kochi City Police PostGIS Schema
-- ==============================================================================

CREATE EXTENSION IF NOT EXISTS postgis;

CREATE TABLE IF NOT EXISTS zones (
    id VARCHAR(64) PRIMARY KEY,
    name VARCHAR(128) NOT NULL,
    boundary GEOGRAPHY(Polygon, 4326) NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_zones_boundary_gist
    ON zones USING GIST (boundary);

CREATE TABLE IF NOT EXISTS units (
    id VARCHAR(64) PRIMARY KEY,
    callsign VARCHAR(64) NOT NULL UNIQUE,
    rank VARCHAR(32) NOT NULL,
    station_id VARCHAR(64) NOT NULL,
    zone_id VARCHAR(64) NOT NULL REFERENCES zones(id) ON DELETE RESTRICT,
    profile_type VARCHAR(16) NOT NULL DEFAULT 'car' CHECK (profile_type IN ('car', 'foot')),
    public_key_pem TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_units_zone_id ON units(zone_id);

CREATE TABLE IF NOT EXISTS operations (
    id VARCHAR(64) PRIMARY KEY,
    title VARCHAR(256) NOT NULL,
    destination GEOGRAPHY(Point, 4326) NOT NULL,
    deadline TIMESTAMPTZ NOT NULL,
    isochrone GEOGRAPHY(Polygon, 4326),
    status VARCHAR(32) NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'PAUSED', 'COMPLETED', 'CANCELLED')),
    routing_profile VARCHAR(16) NOT NULL DEFAULT 'car',
    traffic_mode VARCHAR(32) NOT NULL DEFAULT 'SIMULATED',
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_operations_destination_gist
    ON operations USING GIST (destination);

CREATE INDEX IF NOT EXISTS idx_operations_isochrone_gist
    ON operations USING GIST (isochrone);

CREATE TABLE IF NOT EXISTS operation_units (
    operation_id VARCHAR(64) NOT NULL REFERENCES operations(id) ON DELETE CASCADE,
    unit_id VARCHAR(64) NOT NULL REFERENCES units(id) ON DELETE CASCADE,
    state VARCHAR(32) NOT NULL DEFAULT 'ASSIGNED',
    eta_s DOUBLE PRECISION,
    arrived_at TIMESTAMPTZ,
    acknowledged_at TIMESTAMPTZ,
    route_geojson JSONB,
    suggested_route_geojson JSONB,
    suggested_eta_s DOUBLE PRECISION,
    deviation_count INTEGER NOT NULL DEFAULT 0,
    is_straggler BOOLEAN NOT NULL DEFAULT FALSE,
    is_offline BOOLEAN NOT NULL DEFAULT FALSE,
    inside_isochrone BOOLEAN NOT NULL DEFAULT FALSE,
    distance_to_dest_m DOUBLE PRECISION,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (operation_id, unit_id)
);

CREATE TABLE IF NOT EXISTS positions (
    id BIGSERIAL PRIMARY KEY,
    unit_id VARCHAR(64) NOT NULL REFERENCES units(id) ON DELETE CASCADE,
    ts TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    geom GEOGRAPHY(Point, 4326) NOT NULL,
    speed_kmh DOUBLE PRECISION NOT NULL DEFAULT 0.0,
    source VARCHAR(32) NOT NULL DEFAULT 'SIMULATOR'
);

CREATE INDEX IF NOT EXISTS idx_positions_geom_gist
    ON positions USING GIST (geom);

CREATE INDEX IF NOT EXISTS idx_positions_unit_ts
    ON positions (unit_id, ts DESC);

CREATE TABLE IF NOT EXISTS arrival_nonces (
    nonce VARCHAR(128) PRIMARY KEY,
    operation_id VARCHAR(64) NOT NULL REFERENCES operations(id) ON DELETE CASCADE,
    unit_id VARCHAR(64) NOT NULL REFERENCES units(id) ON DELETE CASCADE,
    expires_at TIMESTAMPTZ NOT NULL,
    used_at TIMESTAMPTZ
);

CREATE OR REPLACE VIEW latest_positions AS
SELECT DISTINCT ON (p.unit_id)
    p.unit_id,
    p.ts,
    p.geom,
    ST_Y(p.geom::geometry) AS lat,
    ST_X(p.geom::geometry) AS lon,
    p.speed_kmh,
    p.source
FROM positions p
ORDER BY p.unit_id, p.ts DESC;
