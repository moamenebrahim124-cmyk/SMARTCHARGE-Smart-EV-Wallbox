-- Rollback of 002_mission_control.sql (drops only the Mission Control tables).
DROP TABLE IF EXISTS device_events;
DROP TABLE IF EXISTS telemetry_samples;
DROP TABLE IF EXISTS audit_log;
DROP TABLE IF EXISTS action_proposals;
DROP TABLE IF EXISTS missions;
DROP TABLE IF EXISTS device_profiles;
