-- SmartCharge cloud relay — Neon Postgres schema.
-- Secrets are never stored in clear text: device secrets, app tokens and
-- pairing codes are stored as SHA-256 hashes.

CREATE TABLE IF NOT EXISTS devices (
  id           text PRIMARY KEY,                 -- e.g. WB-001
  secret_hash  text NOT NULL,                    -- sha256(device secret)
  name         text,
  created_at   timestamptz NOT NULL DEFAULT now(),
  last_seen    timestamptz,
  boot_id      text,
  telemetry    jsonb,                            -- latest protocol-v1 telemetry frame
  watch_until  timestamptz                       -- an app is watching → device syncs fast
);

CREATE TABLE IF NOT EXISTS pair_codes (
  code_hash   text PRIMARY KEY,                  -- sha256(device_id || ':' || 8-digit code)
  device_id   text NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  expires_at  timestamptz NOT NULL,
  used        boolean NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS app_tokens (
  token_hash  text PRIMARY KEY,                  -- sha256(app token)
  device_id   text NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  created_at  timestamptz NOT NULL DEFAULT now(),
  last_used   timestamptz,
  revoked     boolean NOT NULL DEFAULT false
);

CREATE TABLE IF NOT EXISTS commands (
  id          text PRIMARY KEY,                  -- client-generated; duplicate id → rejected
  device_id   text NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  cmd         text NOT NULL,
  args        jsonb,
  created_at  timestamptz NOT NULL DEFAULT now(),
  expires_at  timestamptz NOT NULL,
  status      text NOT NULL DEFAULT 'pending'    -- pending | delivered | ok | rejected | expired
              CHECK (status IN ('pending','delivered','ok','rejected','expired')),
  reason      text,
  data        jsonb,
  acked_at    timestamptz
);
CREATE INDEX IF NOT EXISTS commands_device_pending ON commands (device_id, status, expires_at);

CREATE TABLE IF NOT EXISTS pair_failures (
  ip  text NOT NULL,
  at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS pair_failures_ip_at ON pair_failures (ip, at);

-- Mission Control tables: see migrations/002_mission_control.sql
