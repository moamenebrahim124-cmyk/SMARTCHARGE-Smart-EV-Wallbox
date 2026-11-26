#pragma once
// Where the detector's 1 s frames come from.
//   SIM  — replays the labeled test stream compiled into flash (AnomalySimStream.h,
//          generated from edge_ai/data/processed/labeled_test.csv.gz). Its contactor
//          state is part of the recording, not the device's.
//   REAL — live metering windows aggregated per second (AnomalyTask.cpp, ESP32 only).

#include "AnomalyTypes.h"

namespace anomaly {

class DataSource {
 public:
  virtual ~DataSource() = default;
  virtual Source kind() const = 0;
  // Fills the next frame; false when nothing is available (frame then counts as missing).
  virtual bool next(Frame& out) = 0;
};

// Replays the generated stream in a loop. Portable (host tests use it too).
class SimDataSource : public DataSource {
 public:
  Source kind() const override { return Source::Sim; }
  bool next(Frame& out) override;
  uint32_t position() const { return pos_; }
  uint8_t expectedLabel() const;  // ground-truth label of the frame last returned (tests / logging)
  bool clipStart() const;         // frame last returned starts a new clip: reset the detector

 private:
  uint32_t pos_ = 0, lastPos_ = 0;
};

}  // namespace anomaly
