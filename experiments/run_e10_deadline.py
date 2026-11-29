#!/usr/bin/env python3
"""E10-deadline: the temporal bound at the release boundary.

Valid intents with a deadline ``d`` (and a long freshness window) are held by
the gateway for an induced delay swept across ``d``, then released through the
optimistic recheck or the atomic authorization commit. For every trial we
record the age of the decision at the check (gateway clock, optimistic; store
clock, atomic) and at the middleware call t_m (CLOCK_REALTIME, shared by the
processes of one kernel), and count releases whose age exceeded ``d``:

  late_at_check       admitted although the age at the check exceeded d (must be 0);
  late_at_middleware  admitted in time, but the age at t_m exceeded d: the
                      check-to-middleware interval crossed the deadline.

When the gateway runs on another host, its clock differs from the producer's.
Unless ``--remote-offset-ms`` is given, the offset (gateway clock minus this
host's clock) is measured before and after the run from the ``/clock`` endpoint
of the gateway (NTP-style over an open connection, sample with the smallest round trip), the mean of the
two estimates corrects every gateway timestamp, and both estimates, their round
trips and the raw timestamps are written to every row.
"""

from __future__ import annotations

import argparse
import http.client
import json
import random
import time
import urllib.parse
import uuid
from datetime import datetime, timezone
from pathlib import Path

from common import ADAPTER, RESULTS_DIR, adapter, released, write_csv

RUN = {"line": {"state": "RUN"}, "gripper": {"state": "OPEN"}}


VARIANTS = {  # name -> (gateway mode, extra query)
    "optimistic": ("xair", {}),
    "atomic": ("xair_atomic", {}),
    "atomic_guard": ("xair_atomic", {"release_guard": 1}),
    "atomic_margin3": ("xair_atomic", {"commit_margin_ms": 3}),
}


REMOTE_OFFSET_MS = 0.0   # remote (gateway) clock minus the producer's clock, measured before and after a run
PRODUCER_OFFSET_MS = 0.0  # emulated: the producer stamps its decisions this far ahead of the true time


def measure_offset(samples: int = 40) -> tuple[float, float]:
    """(gateway clock minus this host's clock, round trip) from the fastest of ``samples`` exchanges.

    The TCP connection is opened before the clock is read, so the timed window
    holds one round trip and the gateway stamps its clock near its middle.
    """
    url = urllib.parse.urlsplit(ADAPTER)
    best: tuple[float, float] | None = None
    for _ in range(samples):
        conn = http.client.HTTPConnection(url.hostname, url.port or 80, timeout=10)
        conn.connect()
        t0 = time.time() * 1000.0
        conn.request("GET", "/clock")
        remote = float(json.loads(conn.getresponse().read())["wall_ms"])
        t1 = time.time() * 1000.0
        conn.close()
        sample = (remote - (t0 + t1) / 2.0, t1 - t0)
        if best is None or sample[1] < best[1]:
            best = sample
        time.sleep(0.02)
    assert best is not None
    return best


def ages(row: dict, offset_ms: float) -> None:
    """Fill the true ages at the check and at t_m from the raw timestamps, given the gateway offset."""
    t_d = row["t_decision_ms"]
    wall, gate = row["t_middleware_wall_ms"], row["t_gate_wall_ms"]
    rel = bool(row["gateway_released"])
    age_m = wall - offset_ms - t_d if rel and wall is not None else None
    if row["commit_age_store_ms"] is not None:          # atomic: store clock, same host as the producer
        age_c = row["commit_age_store_ms"] + PRODUCER_OFFSET_MS
    else:
        age_c = gate - offset_ms - t_d if gate is not None else None
    row.update({"remote_offset_ms": offset_ms, "age_at_check_ms": age_c, "age_at_middleware_ms": age_m,
                "late_at_check": int(rel and age_c is not None and age_c > row["deadline_ms"]),
                "late_at_middleware": int(rel and age_m is not None and age_m > row["deadline_ms"])})


def trial(variant: str, deadline_ms: int, delay_ms: float) -> dict:
    mode, extra = VARIANTS[variant]
    t_d = datetime.now(timezone.utc)
    stamped = datetime.fromtimestamp(t_d.timestamp() + PRODUCER_OFFSET_MS / 1000.0, timezone.utc)
    intent = {
        "id": str(uuid.uuid4()), "source": "ai", "timestamp_decision": stamped.isoformat(),
        "freshness_window_ms": 5000, "deadline_ms": deadline_ms,
        "preconditions": [{"expr": "line.state == 'RUN'"}],
        "payload": {"action_type": "RESUME", "target_entity": f"e10d_{uuid.uuid4().hex[:8]}"},
    }
    resp = adapter("intent", intent, mode=mode, publish_delay_ms=delay_ms, **extra)
    row = {
        "mode": variant, "deadline_ms": deadline_ms, "induced_delay_ms": delay_ms,
        "gateway_released": int(released(resp)), "reason": resp.get("reason"),
        "t_decision_ms": t_d.timestamp() * 1000.0,
        "t_gate_wall_ms": resp.get("t_gate_wall_ms"), "t_middleware_wall_ms": resp.get("t_middleware_wall_ms"),
        "commit_age_store_ms": resp.get("commit_age_at_commit_ms") if mode == "xair_atomic" else None,
    }
    ages(row, REMOTE_OFFSET_MS)
    return row


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--deadline-ms", type=int, default=100)
    ap.add_argument("--delays-ms", type=float, nargs=3, default=[75.0, 105.0, 0.5], metavar=("FROM", "TO", "STEP"))
    ap.add_argument("--runs", type=int, default=10, help="Trials per (mode, delay)")
    ap.add_argument("--seed", type=int, default=10)
    ap.add_argument("--producer-offset-ms", type=float, default=0.0,
                    help="emulate a producer clock this far ahead of true time (the gateway then underestimates ages)")
    ap.add_argument("--remote-offset-ms", type=float, default=None,
                    help="clock of the gateway minus the producer's clock; measured from the gateway when omitted")
    ap.add_argument("--out", default=str(RESULTS_DIR / "e10_deadline.csv"))
    args = ap.parse_args()
    global REMOTE_OFFSET_MS, PRODUCER_OFFSET_MS
    PRODUCER_OFFSET_MS = args.producer_offset_ms
    measured = args.remote_offset_ms is None
    before = measure_offset() if measured else (args.remote_offset_ms, None)
    REMOTE_OFFSET_MS = before[0]
    lo, hi, step = args.delays_ms
    delays = [round(lo + k * step, 3) for k in range(int(round((hi - lo) / step)) + 1)]
    plan = [(m, d) for m in VARIANTS for d in delays for _ in range(args.runs)]
    random.Random(args.seed).shuffle(plan)
    adapter("context", RUN)
    rows = [trial(m, args.deadline_ms, d) for m, d in plan]
    after = measure_offset() if measured else before
    offset = (before[0] + after[0]) / 2.0
    for r in rows:
        ages(r, offset)
        r.update({"offset_before_ms": before[0], "offset_after_ms": after[0],
                  "offset_rtt_before_ms": before[1], "offset_rtt_after_ms": after[1],
                  "offset_measured": int(measured), "producer_offset_ms": PRODUCER_OFFSET_MS})
    write_csv(Path(args.out), rows)
    print(json.dumps({"remote_offset_ms": offset, "before": before, "after": after}))
    for m in VARIANTS:
        cell = [r for r in rows if r["mode"] == m]
        print(json.dumps({"mode": m, "trials": len(cell), "released": sum(r["gateway_released"] for r in cell),
                          "late_at_check": sum(r["late_at_check"] for r in cell),
                          "late_at_middleware": sum(r["late_at_middleware"] for r in cell)}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
