"""Phase E — deterministic baseline, Python mirror of firmware src/anomaly/AnomalyRules.h.

Streaming, one 1 s frame at a time, integer counters only, so the C version
(AnomalyRules.h) and this one give bit-identical flags (tests/test_parity.py).

Rules-only classes (no ML needed):
  CURRENT_WHILE_OFF  contactor commanded OFF and i_ev > off_current_a for >= off_s frames
  IMPLAUSIBLE        frame marked valid but V/I non-finite, V < v_min or > v_max,
                     ADC saturated, or i_ev > zero_v_load_a with V < zero_v_v   (immediate)
  DROPOUT_STALE      >= missing_s consecutive invalid frames, or V/I_ev/I_house exactly
                     repeated for >= stale_s consecutive frames
  OVER_LIMIT         house-main current > house_limit_a for >= over_limit_s frames
  ABS_OVERCURRENT    i_ev > abs_oc_a for >= abs_oc_s frames
Pattern rules (baseline for the ML classes, under load for >= warmup_s frames):
  CREEP_RULE         i_ev > creep_a for >= creep_s frames
  FLUCT_RULE         std_i10 > fluct_std_a
  SAG_RULE           slope_vi10 <= sag_slope or vstd10 >= sag_vstd
"""
from __future__ import annotations

import math
from dataclasses import dataclass, field

CURRENT_WHILE_OFF = 1 << 0
IMPLAUSIBLE = 1 << 1
DROPOUT_STALE = 1 << 2
OVER_LIMIT = 1 << 3
ABS_OVERCURRENT = 1 << 4
CREEP_RULE = 1 << 5
FLUCT_RULE = 1 << 6
SAG_RULE = 1 << 7

FLAG_NAMES = {CURRENT_WHILE_OFF: "CURRENT_WHILE_OFF", IMPLAUSIBLE: "IMPLAUSIBLE", DROPOUT_STALE: "DROPOUT_STALE",
              OVER_LIMIT: "OVER_LIMIT", ABS_OVERCURRENT: "ABS_OVERCURRENT", CREEP_RULE: "CREEP_RULE",
              FLUCT_RULE: "FLUCT_RULE", SAG_RULE: "SAG_RULE"}
SAFETY_FLAGS = CURRENT_WHILE_OFF | IMPLAUSIBLE | DROPOUT_STALE | OVER_LIMIT | ABS_OVERCURRENT
PATTERN_FLAGS = CREEP_RULE | FLUCT_RULE | SAG_RULE


@dataclass
class RuleConfig:
    off_current_a: float = 1.0
    off_s: int = 3
    v_min: float = 150.0
    v_max: float = 280.0
    zero_v_v: float = 50.0
    zero_v_load_a: float = 1.0
    missing_s: int = 2
    stale_s: int = 3
    house_limit_a: float = 40.0
    over_limit_s: int = 5
    house_rules: bool = True  # False = EV-only (REAL box, no house CT): no OVER_LIMIT, house ignored by stale check
    abs_oc_a: float = 22.0
    abs_oc_s: int = 2
    creep_a: float = 21.0
    creep_s: int = 5
    fluct_std_a: float = 1.0
    sag_slope: float = -0.5
    sag_vstd: float = 1.2
    load_a: float = 2.0
    warmup_s: int = 12        # pattern rules ignore the first seconds of a load period (ramp-up), as the ML path


@dataclass
class RuleState:
    off: int = 0
    missing: int = 0
    repeat: int = 0
    over: int = 0
    oc: int = 0
    creep: int = 0
    age: int = 0
    last: tuple = field(default_factory=lambda: (math.nan, math.nan, math.nan))


def step(cfg: RuleConfig, st: RuleState, valid: int, contactor: int, v: float, i: float, ih: float,
         saturated: int, std_i10: float, slope_vi10: float, vstd10: float, ready10: int) -> int:
    flags = 0
    if not valid:
        st.missing += 1
        st.repeat = 0
        st.last = (math.nan, math.nan, math.nan)
        st.age = 0
        if st.missing >= cfg.missing_s:
            flags |= DROPOUT_STALE
        return flags
    st.missing = 0
    finite = math.isfinite(v) and math.isfinite(i)
    if (not finite) or saturated or v < cfg.v_min or v > cfg.v_max or (i > cfg.zero_v_load_a and v < cfg.zero_v_v):
        flags |= IMPLAUSIBLE
    cur = (v, i, ih)
    lv, li, lh = st.last
    house_same = (not cfg.house_rules) or ih == lh or (math.isnan(ih) and math.isnan(lh))
    if finite and v == lv and i == li and house_same:
        st.repeat += 1
    else:
        st.repeat = 0
    st.last = cur
    if st.repeat >= cfg.stale_s - 1:
        flags |= DROPOUT_STALE
    if not finite:
        st.off = st.over = st.oc = st.creep = st.age = 0
        return flags
    st.off = st.off + 1 if (not contactor and i > cfg.off_current_a) else 0
    if st.off >= cfg.off_s:
        flags |= CURRENT_WHILE_OFF
    st.over = st.over + 1 if (cfg.house_rules and math.isfinite(ih) and ih > cfg.house_limit_a) else 0
    if st.over >= cfg.over_limit_s:
        flags |= OVER_LIMIT
    st.oc = st.oc + 1 if i > cfg.abs_oc_a else 0
    if st.oc >= cfg.abs_oc_s:
        flags |= ABS_OVERCURRENT
    st.age = st.age + 1 if (contactor and i > cfg.load_a and ready10) else 0
    loaded = st.age >= cfg.warmup_s
    st.creep = st.creep + 1 if (contactor and i > cfg.creep_a) else 0
    if st.creep >= cfg.creep_s:
        flags |= CREEP_RULE
    if loaded and std_i10 > cfg.fluct_std_a:
        flags |= FLUCT_RULE
    if loaded and (slope_vi10 <= cfg.sag_slope or vstd10 >= cfg.sag_vstd):
        flags |= SAG_RULE
    return flags


def baseline_class(flags: int) -> str:
    if flags & IMPLAUSIBLE:
        return "implausible_values"
    if flags & DROPOUT_STALE:
        return "dropout_stale"
    if flags & CURRENT_WHILE_OFF:
        return "current_while_off"
    if flags & OVER_LIMIT:
        return "over_limit"
    if flags & (ABS_OVERCURRENT | CREEP_RULE):
        return "overcurrent_creep"
    if flags & FLUCT_RULE:
        return "current_fluctuation"
    if flags & SAG_RULE:
        return "voltage_sag_under_load"
    return "normal"


def run(frames, feats, cfg: RuleConfig | None = None):
    """Flags for every frame (sessions restart the state)."""
    import numpy as np

    cfg = cfg or RuleConfig()
    out = np.zeros(len(frames), dtype=np.int32)
    sid = frames["session_id"].to_numpy() if "session_id" in frames else np.zeros(len(frames))
    cols = [frames[c].to_numpy() for c in ("valid", "contactor", "v", "i_ev", "i_house", "saturated")]
    fc = [feats[c].to_numpy() for c in ("std_i10", "slope_vi10", "vstd10", "ready10")]
    st, prev = RuleState(), None
    for k in range(len(frames)):
        if sid[k] != prev:
            st, prev = RuleState(), sid[k]
        out[k] = step(cfg, st, int(cols[0][k]), int(cols[1][k]), float(cols[2][k]), float(cols[3][k]),
                      float(cols[4][k]), int(cols[5][k]), float(fc[0][k]), float(fc[1][k]), float(fc[2][k]),
                      int(fc[3][k]))
    return out
