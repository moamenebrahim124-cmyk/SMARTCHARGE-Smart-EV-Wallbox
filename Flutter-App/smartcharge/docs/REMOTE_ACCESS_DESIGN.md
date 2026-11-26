# Remote access (MQTT over TLS) — audit & design

Status: **Phase 1 (audit) and Phase 2 (design) done. Phases 3–7 blocked** on decisions that need the owner's approval (hosting, accounts, cost). Nothing has been deployed or exposed.

## 1. Audit (Phase 1) — what exists today

| Area | Finding |
|---|---|
| Backend / website | **None.** No server code, API routes, database, user accounts, authentication or deployment config exist in the repository (`smartcharge/` = Flutter app, `firmware/` = ESP32). `smartcharge/web/` is only Flutter's web build target. |
| App ↔ wallbox | Direct, local only: protocol v1 over WebSocket `ws://<esp32>/ws` (hello, telemetry 2 Hz, cmd/ack, event, rfid) + REST `/api/*` (`docs/ESP32_PROTOCOL.md`). No authentication on the ESP32 API (LAN/AP only). |
| App structure | `WallboxService` interface → `Esp32WallboxService` (WebSocket/HTTP transports) or `MockWallboxService`; `WallboxController` (ChangeNotifier) is the single UI state source; DI in `core/di/app_scope.dart`; settings in `shared_preferences`. |
| Firmware | `WallboxController` is the single authority over the contactor; commands are validated against state (START only from READY after RFID). Wi-Fi: own AP `SmartCharge-WB001`, STA via serial provisioning. Contactor/measurement still **simulated**; real relay on GPIO12 (Phase 3, low voltage only). Flash use 88 % (default partition), ~154 KB free heap. |
| Safety-relevant gap already known | On client disconnect the ESP32 keeps an active session running (app is a remote). Policy decision pending (see handoff.md §8). |

Consequence: the requested "reuse the existing backend authentication and authorization" is not possible — a backend, an identity provider and a database have to be introduced. That is an architectural and cost decision for the owner.

## 2. Proposed architecture (Phase 2)

```
Flutter app ──HTTPS (JWT)──► Backend API ──MQTT/TLS──► Managed broker ◄──MQTT/TLS (X.509)── ESP32
        ◄──WebSocket/SSE (JWT)──┘          (per-device ACL)
```

* **Backend** (owner chooses hosting): REST + WebSocket/SSE. Owns users, device ownership, command issuing, audit log. The only MQTT client with command-publish rights.
* **Broker**: managed MQTT with per-client certificates and topic ACLs (e.g. AWS IoT Core, HiveMQ Cloud, EMQX Cloud) or self-hosted Mosquitto/EMQX behind TLS.
* **App**: never holds broker credentials. Local mode (current WebSocket to the ESP32) stays as-is; a new `RemoteWallboxService` implements the same `WallboxService` interface, so screens do not change.
* **ESP32**: outbound-only TLS MQTT client (no port forwarding), device certificate + private key in NVS (encrypted NVS with flash encryption recommended), broker CA pinned.

### Device identity & provisioning
* One X.509 client certificate per wallbox, CN = device id (`WB-001`); private key generated on/for the device, never in source control.
* Provisioning over the existing USB serial console (`provision mqtt …`) at the bench; QR/claim code printed on the device binds it to a user account in the backend (claim code single-use, expires).

### Topics (per-device ACL: a device can only use `wb/<its-id>/…`)
| Topic | Direction | QoS | Retained | Content |
|---|---|---|---|---|
| `wb/<id>/status` | device → | 1 | yes | `online`/`offline` (LWT = `offline`) |
| `wb/<id>/telemetry` | device → | 0 | no | same JSON as protocol v1 telemetry, 1/5 s when idle, 1 s when charging |
| `wb/<id>/event` | device → | 1 | no | protocol v1 events |
| `wb/<id>/cmd` | backend → device | 1 | **no** | command envelope |
| `wb/<id>/ack` | device → backend | 1 | no | ack envelope |

### Command envelope
```json
{"v":1,"id":"<uuid-v4>","cmd":"STOP_CHARGING","issuedAt":1760000000,"expiresAt":1760000030,"user":"<userId>","args":{}}
```
Device rules: reject if `expiresAt` passed (device time from SNTP; reject all commands while time is unsynced), if `id` seen in the last 256 ids (duplicate), if malformed, or if the command is not allowed remotely. Ack: `{"v":1,"id":…,"ok":false,"reason":"EXPIRED|DUPLICATE|MALFORMED|NOT_AUTHORIZED|<existing Reject>"}`.

### Safety rules (device-side, independent of the cloud)
* Remote commands go through the same `WallboxController` checks as local ones; the cloud can never close the contactor directly.
* **START remotely** only from READY (local RFID authentication still required) and only after all local interlocks (Control Pilot state C/D, contactor feedback, faults) pass — never "energize because a message arrived".
* STOP is always accepted (also when expired? → accepted, stopping is always safe).
* Boot / reconnect: contactor OFF at boot; no automatic restart after connectivity returns; retained commands are disabled (non-retained `cmd`).
* Broker/backend loss: configurable policy (default proposal: continue an active session locally, refuse new remote starts; owner decides — same open decision as the local comm-loss policy).

### Backend data model (sketch)
`users`, `devices(id, ownerId, certFingerprint, claimCodeHash, lastSeen)`, `commands(id, deviceId, userId, cmd, issuedAt, expiresAt, status, ackReason)`, `audit_log`. Authorization: a user may only read/control devices they own (checked on every API call and WebSocket subscription).

## 3. Decisions needed from the owner (blockers)
1. **Hosting & broker** — managed vs. self-hosted, region, budget (all options cost money or need a public server; not deployed without approval).
2. **Identity** — which login (email/password, Google, phone OTP) and who may control a wallbox (owner only / shared users).
3. **Remote START** — allowed at all? Proposal: remote STOP + monitoring only, START only after local RFID.
4. **Comm-loss policy** — keep charging vs. stop (affects local and remote).
5. **Firmware budget** — TLS + MQTT needs ~40–60 KB heap and ~100 KB flash; a partition change (`min_spiffs`) may be required.

## 4. Implementation plan once approved
3. Backend (API, auth, device registry, command service, MQTT bridge, WebSocket/SSE fan-out) + migrations + tests (auth, cross-device access, duplicate/expired commands).
4. ESP32: `MqttLink` module (WiFiClientSecure + CA pin, exponential backoff 1→60 s, LWT, envelope validation, ack), SNTP, provisioning commands; HIL tests with a local Mosquitto (TLS, test CA) on the bench.
5. App: `RemoteWallboxService` (HTTPS + WebSocket with JWT) selectable next to local mode; existing screens reused.
6. Tests incl. reconnection and state consistency; 7. Docs: deployment, broker ACLs, TLS/CA rotation, provisioning, secrets, rollback, and the mobile-data end-to-end test procedure.

**Remote control is not claimed to work** until a real end-to-end test with the phone on mobile data and the wallbox on a different network has passed.
