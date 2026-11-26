"""Phase J 5-6: feature definition (Python side) and every baseline rule, positive + negative."""
import math

import numpy as np
import pandas as pd
import pytest

import features as F
import rules as R


def frames(i, v=None, contactor=1, house=5.0, valid=1, saturated=0):
    n = len(i)
    i = np.asarray(i, dtype=float)
    v = np.full(n, 230.0) if v is None else np.asarray(v, dtype=float)
    return pd.DataFrame({"session_id": "s", "valid": valid, "contactor": contactor, "v": v, "i_ev": i,
                         "i_house": house + np.nan_to_num(i), "p": v * i * 0.98, "s": v * i, "saturated": saturated})


def last_flags(fr):
    return int(R.run(fr, F.compute(fr))[-1])


def test_features_known_values():
    f = F.compute(frames([10, 12] * 5))
    assert f["std_i10"].iloc[-1] == pytest.approx(1.0) and f["range_i10"].iloc[-1] == pytest.approx(2.0)
    ramp = np.arange(10, 20, dtype=float)
    f = F.compute(frames(ramp, v=230 - 0.5 * ramp))
    assert f["slope_vi10"].iloc[-1] == pytest.approx(-0.5, abs=1e-9)
    assert f["rstd_i10"].iloc[-1] == pytest.approx(0.0, abs=1e-6) and f["std_i10"].iloc[-1] > 2
    f = F.compute(frames(10 + np.arange(60) / 60.0))
    assert f["itrend60"].iloc[-1] == pytest.approx(1.0, abs=1e-9)
    assert F.compute(frames([16] * 4))["ready10"].iloc[-1] == 0


@pytest.mark.parametrize("name,fr,bit,expect", [
    ("cwo 3 s", frames([5] * 3, contactor=0), R.CURRENT_WHILE_OFF, True),
    ("cwo 2 s", frames([5] * 2, contactor=0), R.CURRENT_WHILE_OFF, False),
    ("cwo contactor on", frames([5] * 10), R.CURRENT_WHILE_OFF, False),
    ("implausible 290 V", frames([0], v=[290]), R.IMPLAUSIBLE, True),
    ("implausible 0 V with 16 A", frames([16], v=[2]), R.IMPLAUSIBLE, True),
    ("implausible NaN", frames([np.nan], v=[230]), R.IMPLAUSIBLE, True),
    ("implausible saturated", frames([70.7], saturated=1), R.IMPLAUSIBLE, True),
    ("implausible normal", frames(16 + 0.01 * np.arange(30), v=225 + 0.01 * np.arange(30)), R.IMPLAUSIBLE, False),
    ("dropout 2 missing", frames([16, 16], valid=0), R.DROPOUT_STALE, True),
    ("dropout 1 missing", frames([16], valid=0), R.DROPOUT_STALE, False),
    ("stale 3 identical", frames([16] * 3), R.DROPOUT_STALE, True),
    ("stale changing", frames([16] * 30, v=230 + 0.01 * np.arange(30)), R.DROPOUT_STALE, False),
    ("over limit 5 s", frames([16] * 5, v=225 + 0.01 * np.arange(5), house=26), R.OVER_LIMIT, True),
    ("over limit 4 s", frames([16] * 4, v=225 + 0.01 * np.arange(4), house=26), R.OVER_LIMIT, False),
    ("abs oc", frames([22.5] * 2, v=[225, 225.01]), R.ABS_OVERCURRENT, True),
    ("creep 21.3 A", frames([21.3] * 5, v=225 + 0.01 * np.arange(5)), R.CREEP_RULE, True),
    ("creep 20 A", frames([20.0] * 60, v=225 + 0.01 * np.arange(60)), R.CREEP_RULE, False),
    ("fluct cycling", frames([16, 16, 8, 8] * 8, v=225 + 0.01 * np.arange(32)), R.FLUCT_RULE, True),
    ("fluct warm-up", frames([16, 16, 8, 8] * 2, v=225 + 0.01 * np.arange(8)), R.FLUCT_RULE, False),
    ("sag 1 V/A", frames([16, 16, 12, 12] * 8, v=232 - np.array([16, 16, 12, 12] * 8, dtype=float)), R.SAG_RULE, True),
    ("sag normal 0.09 ohm", frames([16, 16, 14, 14] * 15, v=232 - 0.09 * np.array([16, 16, 14, 14] * 15) + 0.001 * np.arange(60)),
     R.SAG_RULE, False),
])
def test_rules(name, fr, bit, expect):
    assert bool(last_flags(fr) & bit) == expect, name


def test_baseline_class_priority():
    assert R.baseline_class(R.IMPLAUSIBLE | R.FLUCT_RULE) == "implausible_values"
    assert R.baseline_class(R.ABS_OVERCURRENT) == "overcurrent_creep"
    assert R.baseline_class(0) == "normal"
    assert not math.isnan(R.RuleConfig().house_limit_a)
