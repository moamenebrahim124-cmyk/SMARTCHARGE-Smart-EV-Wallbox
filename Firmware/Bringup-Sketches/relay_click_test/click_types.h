#pragma once
// Kept in a header so the Arduino prototype generator sees it first.

struct Win {
  float vrms, irms;
  bool vOk, iOk;
  char why[48];
};
