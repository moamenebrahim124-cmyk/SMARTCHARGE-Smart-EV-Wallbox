-- AI Mission Control (2026-10-24). Additive only: no existing table changes.
-- Apply after schema.sql 001 tables. Rollback: migrations/002_mission_control.down.sql

CREATE TABLE IF NOT EXISTS device_profiles (
  device_id   text PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE,
  profile     jsonb NOT NULL,                    -- user-entered vehicle/tariff/window data
  updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS missions (
  id             text PRIMARY KEY,
  device_id      text NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  status         text NOT NULL CHECK (status IN ('DRAFT','VALIDATED','SIMULATED','AWAITING_APPROVAL','ACTIVE',
                   'PAUSED','NEEDS_INTERVENTION','COMPLETED','FAILED','CANCELLED')),
  status_reason  text,
  spec           jsonb NOT NULL,
  resolved       jsonb,
  plan           jsonb,                          -- Digital Twin comparison (SIMULATED)
  progress       jsonb,
  created_by     text NOT NULL,                  -- user | agent
  dedupe_key     text NOT NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  activated_at   timestamptz,
  version        integer NOT NULL DEFAULT 1      -- optimistic concurrency
);
CREATE INDEX IF NOT EXISTS missions_device_status ON missions (device_id, status);

CREATE TABLE IF NOT EXISTS action_proposals (
  id           text PRIMARY KEY,
  device_id    text NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  action       text NOT NULL CHECK (action IN ('STOP','PAUSE','RESUME')),
  reason       text,
  mission_id   text,
  proposed_by  text NOT NULL,                    -- agent | user
  status       text NOT NULL DEFAULT 'pending'
               CHECK (status IN ('pending','rejected','expired','blocked','simulated','sent')),
  created_at   timestamptz NOT NULL DEFAULT now(),
  expires_at   timestamptz NOT NULL,
  decided_at   timestamptz,
  command_id   text,                             -- id in commands when sent (live mode)
  result       jsonb
);
CREATE INDEX IF NOT EXISTS action_proposals_device ON action_proposals (device_id, status);

CREATE TABLE IF NOT EXISTS audit_log (
  id         text PRIMARY KEY,
  device_id  text NOT NULL,
  at         timestamptz NOT NULL DEFAULT now(),
  actor      text NOT NULL,                      -- user | agent | system
  action     text NOT NULL,
  outcome    text NOT NULL,                      -- ok | rejected | error | simulated | proposed
  detail     jsonb
);
CREATE INDEX IF NOT EXISTS audit_log_device_at ON audit_log (device_id, at);

CREATE TABLE IF NOT EXISTS telemetry_samples (
  device_id   text NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  at          timestamptz NOT NULL,
  state       text,
  power_w     double precision,
  energy_wh   double precision,
  current_a   double precision,
  voltage_v   double precision,
  house_a     double precision,
  session_id  text,
  provenance  text                               -- REAL | UNVERIFIED | SIMULATED | UNKNOWN
);
CREATE INDEX IF NOT EXISTS telemetry_samples_device_at ON telemetry_samples (device_id, at);

CREATE TABLE IF NOT EXISTS device_events (
  device_id   text NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  at          timestamptz NOT NULL,
  kind        text NOT NULL,                     -- STATE | FAULTS
  from_state  text,
  to_state    text,
  detail      text
);
CREATE INDEX IF NOT EXISTS device_events_device_at ON device_events (device_id, at);
