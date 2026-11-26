#include "AnomalyDataSource.h"

#include <math.h>

#include "AnomalySimStream.h"

namespace anomaly {

bool SimDataSource::next(Frame& out) {
  const sim::Row& r = sim::kStream[pos_];
  auto dec = [](int16_t x, float scale) { return x == sim::kNan ? NAN : (float)x / scale; };
  out.valid = r.flags & 1;
  out.contactor = (r.flags >> 1) & 1;
  out.saturated = (r.flags >> 2) & 1;
  out.v = dec(r.v, sim::kVScale);
  out.iEv = dec(r.i, sim::kIScale);
  out.iHouse = dec(r.h, sim::kIScale);
  out.s = out.v * out.iEv;
  out.p = out.s * ((float)r.pf / sim::kPfScale);
  lastPos_ = pos_;
  pos_ = (pos_ + 1) % sim::kFrames;
  return true;
}

uint8_t SimDataSource::expectedLabel() const { return (sim::kStream[lastPos_].flags >> 4) & 7; }

bool SimDataSource::clipStart() const { return (sim::kStream[lastPos_].flags >> 3) & 1; }

}  // namespace anomaly
