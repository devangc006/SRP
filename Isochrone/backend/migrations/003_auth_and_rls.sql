-- ==============================================================================
-- Migration 003: Supabase Auth Account Mapping + Row Level Security (RLS)
-- ==============================================================================

ALTER TABLE units
    ADD COLUMN IF NOT EXISTS badge_no VARCHAR(64),
    ADD COLUMN IF NOT EXISTS auth_email VARCHAR(255),
    ADD COLUMN IF NOT EXISTS auth_user_id UUID;

UPDATE units
SET
    badge_no = COALESCE(badge_no, UPPER(callsign)),
    auth_email = COALESCE(auth_email, LOWER(callsign) || '@kochi.police')
WHERE badge_no IS NULL OR auth_email IS NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_units_badge_no_unique
    ON units (UPPER(badge_no))
    WHERE badge_no IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_units_auth_email_unique
    ON units (LOWER(auth_email))
    WHERE auth_email IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_units_auth_user_id_unique
    ON units (auth_user_id)
    WHERE auth_user_id IS NOT NULL;

-- Lock down direct Supabase PostgREST access.
-- FastAPI connects via the database owner/postgres role (bypasses RLS) and enforces
-- all JWT verification and chain-of-command visibility server-side.
ALTER TABLE zones ENABLE ROW LEVEL SECURITY;
ALTER TABLE units ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations ENABLE ROW LEVEL SECURITY;
ALTER TABLE operation_units ENABLE ROW LEVEL SECURITY;
ALTER TABLE positions ENABLE ROW LEVEL SECURITY;
ALTER TABLE arrival_nonces ENABLE ROW LEVEL SECURITY;
