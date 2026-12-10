-- Target the PrinterUpkeep schema (see migration 001).
SET search_path TO printerupkeep, public;

-- ============================================================================
-- Migration 009: Single sign-on (OIDC / Authentik), form branding, backups
--
--   * users.oidc_subject  — the IdP's stable `sub` for a user, so an SSO login
--     maps to the same account even if their username/email changes upstream.
--   * users.auth_provider — 'local' (password) or 'oidc'; informational, used
--     by the Users screen.
--   * auth_handoff_codes  — single-use, 60-second codes that hand an SSO
--     session from the API callback to the web app without putting the JWT in
--     a URL. Stored hashed and in the database (not in memory) so any API
--     replica can redeem them.
--   * Branding image slots for the requisition form: header banner (first
--     page) and footer (every page), alongside the existing org_logo
--     (coat of arms). Stored as base64 PNG/JPEG in settings.
-- ============================================================================

ALTER TABLE users
    ADD COLUMN IF NOT EXISTS oidc_subject  TEXT,
    ADD COLUMN IF NOT EXISTS auth_provider TEXT NOT NULL DEFAULT 'local'
        CHECK (auth_provider IN ('local', 'oidc'));

CREATE UNIQUE INDEX IF NOT EXISTS ux_users_oidc_subject ON users (oidc_subject)
    WHERE oidc_subject IS NOT NULL;

CREATE TABLE IF NOT EXISTS auth_handoff_codes (
    code_hash  TEXT PRIMARY KEY,                 -- sha256 of the code; the code itself is never stored
    user_id    UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    expires_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ix_auth_handoff_expires ON auth_handoff_codes (expires_at);

INSERT INTO settings (key, value, description) VALUES
    ('org_banner', '', 'Header banner image shown across the top of the first page of requisition forms'),
    ('org_footer', '', 'Footer image shown at the bottom of every page of requisition forms')
ON CONFLICT (key) DO NOTHING;

UPDATE settings SET description = 'Coat of arms image shown in the requisition form header (first page)'
WHERE key = 'org_logo';
