#pragma once
// The ONE automatic-resume gate of the controller — pure C++, host-testable.
//
// A session that the controller paused by itself (load management, Run 6
// undervoltage) resumes only when EVERY automatic pause cause has cleared, the
// controller's normal START/resume preconditions pass (grid, faults, load
// management) and the minimum relay switch interval has elapsed. A user pause
// (PAUSE_CHARGING) is never resumed automatically. No other path switches the
// relay back on.

struct AutoResumeInputs {
  bool paused = false;            // state is PAUSED with the session open
  bool pausedByLm = false;        // pause cause: load management
  bool pausedByUv = false;        // pause cause: undervoltage
  bool lmOk = true;               // load management currently allows charging
  bool uvOk = true;               // undervoltage policy currently allows charging
  bool minSwitchElapsed = false;  // anti-chatter interval since the last relay switch
  bool preconditionsOk = false;   // WallboxController::preconditions() == None
};

inline bool autoResumeAllowed(const AutoResumeInputs& in) {
  if (!in.paused || !(in.pausedByLm || in.pausedByUv)) return false;  // nothing paused automatically
  if (!in.lmOk || !in.uvOk) return false;                             // a cause is still active
  return in.minSwitchElapsed && in.preconditionsOk;
}
