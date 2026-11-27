#pragma once
// Grid (mains) presence debounce — pure C++ (no Arduino), host-tested in
// test/test_mains_presence. Used by WallboxController.
//
// Input per valid voltage window: is it mains? (chv::mainsCheck: >= 150 V, valid
// 50 Hz zero crossings, sine-like crest factor). Two consecutive windows flip the
// state (~0.5 s). Windows with an invalid voltage channel are not fed (state kept).
// Lost: the controller ends the session (GRID_LOSS) and switches the coil logic OFF.
// Restored: the box goes IDLE; charging NEVER resumes automatically.

#include <stdint.h>

enum class GridEvent : uint8_t { None, Lost, Restored };

class GridPresence {
 public:
  explicit GridPresence(bool initiallyPresent = true) : present_(initiallyPresent) {}

  GridEvent update(bool mainsWindow) {
    votes_ = mainsWindow ? (votes_ < 2 ? votes_ + 1 : 2) : (votes_ > -2 ? votes_ - 1 : -2);
    if (present_ && votes_ <= -2) {
      present_ = false;
      return GridEvent::Lost;
    }
    if (!present_ && votes_ >= 2) {
      present_ = true;
      return GridEvent::Restored;
    }
    return GridEvent::None;
  }

  bool present() const { return present_; }

 private:
  bool present_;
  int votes_ = 0;
};
