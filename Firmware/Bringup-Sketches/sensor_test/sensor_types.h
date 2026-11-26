#pragma once
// Kept in a header so the Arduino prototype generator sees these types first.

enum Status { ST_OK, ST_CLIP, ST_MID, ST_FLAT };
static const char* statusName(Status s) {
  switch (s) { case ST_OK: return "OK"; case ST_CLIP: return "CLIPPING"; case ST_MID: return "MIDPOINT_OUT_OF_RANGE"; default: return "FLAT_SIGNAL"; }
}

struct ChStats {
  float mn, mx, mean, rmsMv;
  Status st;
  bool ok() const { return st == ST_OK; }
};
