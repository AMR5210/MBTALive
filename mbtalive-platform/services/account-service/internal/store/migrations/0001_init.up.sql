CREATE TABLE IF NOT EXISTS users (
    id           TEXT        PRIMARY KEY,
    provider     TEXT        NOT NULL,
    provider_sub TEXT        NOT NULL,
    email        TEXT,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (provider, provider_sub)
);

-- Refresh tokens are stored as a SHA-256 hash, never the raw value handed to
-- the client (see internal/account.hashToken) - a leaked row here is useless
-- without also breaking SHA-256. revoked_at is set on every consume (login,
-- refresh-rotation, logout), making each refresh token strictly single-use.
CREATE TABLE IF NOT EXISTS refresh_tokens (
    token_hash TEXT        PRIMARY KEY,
    user_id    TEXT        NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    issued_at  TIMESTAMPTZ NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL,
    revoked_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS refresh_tokens_user_idx ON refresh_tokens (user_id);

-- Mirrors MBTALive/MBTALive/CommuteModel.swift's Commute struct. id is
-- client-generated (the iOS app already creates a UUID on-device for every
-- commute, logged in or not - see CommuteManager.swift) so the same commute
-- has the same identity locally and once synced.
CREATE TABLE IF NOT EXISTS commutes (
    id                    TEXT        PRIMARY KEY,
    user_id               TEXT        NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    name                  TEXT        NOT NULL,
    route_id              TEXT        NOT NULL,
    route_name            TEXT        NOT NULL,
    stop_id               TEXT        NOT NULL,
    stop_name             TEXT        NOT NULL,
    direction_id          SMALLINT    NOT NULL,
    direction_name        TEXT        NOT NULL,
    arrival_hour          SMALLINT    NOT NULL,
    arrival_minute        SMALLINT    NOT NULL,
    total_travel_minutes  INTEGER     NOT NULL,
    notify_minutes_before INTEGER     NOT NULL,
    -- Comma-separated Weekday raw values (1=Mon..7=Sun), e.g. "1,2,3,4,5".
    -- Deliberately not a native SMALLINT[] column: it reads and writes as a
    -- single scalar through pgx without depending on array-codec scanning
    -- behavior this repo's sandbox has no live Postgres to verify against.
    active_days           TEXT        NOT NULL,
    is_enabled            BOOLEAN     NOT NULL DEFAULT true,
    live_activity_window  JSONB,
    created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at            TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS commutes_user_idx ON commutes (user_id);
