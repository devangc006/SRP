-- ==============================================================================
-- Migration 004: Firebase Cloud Messaging (FCM) Device Token Storage
-- ==============================================================================

ALTER TABLE units
    ADD COLUMN IF NOT EXISTS fcm_token TEXT;
