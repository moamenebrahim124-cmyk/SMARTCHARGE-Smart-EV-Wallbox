// Host tests: communication-loss policy (core/CommLink.h). Run 6.
// Build & run:  g++ -std=c++17 -Wall -Wextra -I../../smartcharge_wallbox/src test_comm_link.cpp -o t && ./t
#include <cstdio>

#include "core/CommLink.h"

static int checks = 0, failures = 0;
static void check(bool ok, const char* what) {
  checks++;
  if (!ok) failures++;
  printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
}

// Run the link for `ms` with the given channel states, 100 ms ticks.
static uint32_t run(CommLink& l, uint32_t t, uint32_t ms, bool app, bool cloud, bool session = true) {
  const bool up[kLinkChannels] = {app, cloud};
  const uint32_t end = t + ms;
  for (; t < end; t += 100) l.update(up, session, t);
  l.update(up, session, t);
  return t;
}

int main() {
  {
    CommLink l;
    check(l.state() == LinkState::Online && l.remoteCommandsAllowed(), "boot: ONLINE, remote commands allowed");
    run(l, 0, 60000, false, false);
    check(l.state() == LinkState::Online, "no channel ever up (bench, REST only): nothing expected, ONLINE");
  }
  {
    CommLink l;
    uint32_t t = run(l, 0, 5000, true, true);
    t = run(l, t, 10000, false, false);  // Wi-Fi drop: app + cloud down for 10 s (< 15 s grace)
    check(l.state() == LinkState::Online, "outage shorter than the 15 s grace: still ONLINE");
    t = run(l, t, 6000, false, false);
    check(l.state() == LinkState::Offline && !l.remoteCommandsAllowed(), "Wi-Fi lost > 15 s: OFFLINE, remote commands rejected");
    check(l.outages() == 1, "one outage counted");
    t = run(l, t, 600000, false, false, true);
    check(l.state() == LinkState::Offline, "session active: stays OFFLINE for a 10 min outage (never forgotten)");
    t = run(l, t, 1000, false, true);
    check(l.state() == LinkState::Reconnected && !l.remoteCommandsAllowed(),
          "cloud back: RECONNECTED, remote commands still rejected until sync");
    check(l.lastOutageMs() >= 600000, "outage duration recorded");
    l.markSynced(t);
    check(l.state() == LinkState::Online && l.remoteCommandsAllowed() && l.syncs() == 1,
          "buffer synced: ONLINE, remote commands re-enabled");
  }
  {
    CommLink l;
    uint32_t t = run(l, 0, 1000, true, true);
    t = run(l, t, 60000, true, false);
    check(l.state() == LinkState::Online, "backend lost, app still on the LAN: ONLINE (local app controls)");
    t = run(l, t, 60000, false, true);
    check(l.state() == LinkState::Online, "phone left home, cloud up: ONLINE (remote STOP via cloud possible)");
    t = run(l, t, 20000, false, false);
    check(l.state() == LinkState::Offline && l.lostChannel() >= 0, "both paths down: OFFLINE");
    t = run(l, t, 1000, true, false);
    check(l.state() == LinkState::Reconnected, "app reconnects: RECONNECTED");
    t = run(l, t, 20000, false, false);
    check(l.state() == LinkState::Offline, "RECONNECTED -> OFFLINE again if the path drops before the sync");
    l.markSynced(t);
    check(l.state() == LinkState::Offline, "markSynced while OFFLINE has no effect");
  }
  {
    CommLink l;
    uint32_t t = run(l, 0, 1000, true, false, /*session=*/false);
    t = run(l, t, 20000, false, false, false);
    check(l.state() == LinkState::Offline, "app closed (AP mode, no cloud): OFFLINE after the grace");
    t = run(l, t, 300000, false, false, false);
    check(!l.expected(kChApp), "no session: a channel down for 5 min is no longer expected");
    check(l.state() == LinkState::Reconnected, "... link leaves OFFLINE (RECONNECTED, waits for a sync)");
    l.markSynced(t);
    run(l, t, 60000, false, false, false);
    check(l.state() == LinkState::Online, "forgotten channel no longer blocks remote control");
  }

  // Run 7: STOP is always accepted (safe state); START / resume / config are
  // rejected while OFFLINE / RECONNECTED and accepted again once ONLINE.
  {
    CommLink l;
    uint32_t t = run(l, 0, 5000, true, true);
    check(l.remoteCommandAllowed("START_CHARGING") && l.remoteCommandAllowed("STOP_CHARGING"),
          "ONLINE: remote START and STOP accepted");
    t = run(l, t, 20000, false, false);
    check(l.state() == LinkState::Offline, "Wi-Fi lost: OFFLINE");
    check(l.remoteCommandAllowed("STOP_CHARGING"), "OFFLINE: remote STOP accepted");
    check(l.remoteCommandAllowed("/api/charging/stop"), "OFFLINE: REST stop route accepted");
    check(!l.remoteCommandAllowed("START_CHARGING"), "OFFLINE: remote START rejected");
    check(!l.remoteCommandAllowed("RESUME_CHARGING") && !l.remoteCommandAllowed("/api/charging/resume"),
          "OFFLINE: remote resume rejected (protocol + REST)");
    check(!l.remoteCommandAllowed("SET_CONFIG") && !l.remoteCommandAllowed("CLEAR_FAULTS") &&
              !l.remoteCommandAllowed("PAUSE_CHARGING") && !l.remoteCommandAllowed("REQUEST_AUTHORIZATION"),
          "OFFLINE: configuration / other control changes rejected");
    check(!l.remoteCommandAllowed("") && !l.remoteCommandAllowed(nullptr) && !l.remoteCommandAllowed("STOP"),
          "OFFLINE: empty / unknown names are not treated as STOP");
    t = run(l, t, 1000, false, true);
    check(l.state() == LinkState::Reconnected && l.remoteCommandAllowed("STOP_CHARGING") &&
              !l.remoteCommandAllowed("START_CHARGING"),
          "RECONNECTED: STOP accepted, START still rejected until sync");
    l.markSynced(t);
    check(l.remoteCommandAllowed("START_CHARGING"), "synced: START accepted again");
  }

  // Offline buffer.
  {
    OfflineBuffer b;
    b.clear();
    check(b.empty() && OfflineBuffer::bytes() == 1920, "buffer: 120 samples x 16 B = 1920 B RAM");
    OfflineSample s{};
    int kept = 0;
    for (uint32_t t = 0; t < 30u * 60000u; t += 1000) {
      s.atMs = t;
      kept += b.offer(s);
    }
    check(b.count() == 120 && kept == 120 && b.intervalMs() == 15000, "30 min at 1 s offers: 120 samples, 15 s spacing");
    for (uint32_t t = 30u * 60000u; t < 90u * 60000u; t += 1000) {
      s.atMs = t;
      b.offer(s);
    }
    check(b.count() <= 120 && b.intervalMs() == 60000 && b.dropped() > 0, "90 min: decimated to 60 s spacing, still <= 120");
    check(b.at(0).atMs == 0 && b.at(b.count() - 1).atMs >= 88u * 60000u, "whole outage still covered (first and last sample)");
    for (int i = 0; i < 10; i++) b.noteSessionEnded("S-02401");
    check(b.sessionCount() == OfflineBuffer::kMaxEndedSessions, "ended-session list capped at 8");
    b.setFirstEventId(42);
    b.setFirstEventId(50);
    check(b.firstEventId() == 42, "first event id of the outage kept");
    b.clear();
    check(b.empty(), "clear() after sync");
  }

  printf("\n%d/%d checks passed\n", checks - failures, checks);
  return failures ? 1 : 0;
}
