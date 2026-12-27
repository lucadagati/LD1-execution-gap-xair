#!/usr/bin/env python3
"""Graphical abstract (Elsevier: at least 1328 x 531 px, w x h), from the frozen summary.

Left: where the last check runs, from decision to effect. Right: width of the interval a check on a replica leaves uncovered.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import matplotlib
import matplotlib.ticker

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from matplotlib.patches import FancyBboxPatch  # noqa: E402

from common import ROOT  # noqa: E402
from plot_key_results import AQUA, BLUE, GRID, INK, MUTED, ORANGE  # noqa: E402

RED = "#c62e2e"


def effects(src: dict, key: str, cells: tuple[str, ...]) -> tuple[int, int]:
    k = n = 0
    for c in src:
        for cell in cells:
            e = c.get(key, {}).get(cell)
            if e:
                k += e["stale_effects"]["k"]; n += e["stale_effects"]["n"]
    return k, n


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--summary", type=Path, default=ROOT / "data" / "execution-gap" / "paper_metrics_summary.json")
    ap.add_argument("--out", type=Path, default=ROOT / "journal" / "figures" / "graphical_abstract.png")
    a = ap.parse_args()
    d = json.loads(a.summary.read_text())
    dist = d["distributed"]
    camps = [dist] + list(dist.get("campaigns", {}).values())
    sources = [("Emulated OPC UA\ncontroller", "e21", camps, "plc"),
               ("Physical node,\nwide area", "e21", [d.get("physical", {})], "plc"),
               ("Physical node,\nWi-Fi LAN", "e21", [d.get("lan", {})], "plc"),
               ("OpenPLC\nruntime", "e24", [d.get("openplc", {})], "openplc")]
    sources = [s for s in sources if any(c.get(s[1]) for c in s[2])]

    fig = plt.figure(figsize=(10.0, 4.0), dpi=400)
    fig.patch.set_facecolor("white")
    # --- left: timeline
    ax = fig.add_axes([0.01, 0.04, 0.55, 0.80])
    ax.set_xlim(0, 10); ax.set_ylim(0, 6); ax.axis("off")
    fig.text(0.015, 0.92, "Execution gap: a check on a replica is not enough", fontsize=16, weight="bold", color=INK)
    ax.text(0.15, 5.25, "A command valid when decided may take effect on a changed plant.",
            fontsize=10.5, color=MUTED)
    ax.annotate("", xy=(9.85, 3.45), xytext=(0.3, 3.45), arrowprops=dict(arrowstyle="-|>", color=INK, lw=1.6))
    for x, lab, sub in ((0.7, "$t_d$", "decision"), (2.5, "$t_v$", "validation"), (4.6, "$t_g$ / $t_c$", "last check"),
                        (6.8, "$t_m$", "release"), (8.9, "$t_a$", "effect")):
        ax.plot([x], [3.45], "o", color=INK, ms=7)
        ax.text(x, 3.95, lab, ha="center", fontsize=13, color=INK)
        ax.text(x, 2.85, sub, ha="center", fontsize=10.5, color=MUTED)
    ax.plot([4.6, 8.9], [2.35, 2.35], color=RED, lw=6, solid_capstyle="butt")
    ax.text(6.75, 1.85, "a change after a check on a replica escapes it", ha="center", fontsize=10.5, color=RED)
    ax.add_patch(FancyBboxPatch((7.45, 0.2), 2.45, 1.2, boxstyle="round,pad=0.05", fc="#e8f7f1", ec="#1baf7a", lw=1.5))
    ax.text(8.67, 0.8, "controller compares\nits own version\nin the scan,\nsoftware or FPGA", ha="center", va="center", fontsize=8.5,
            color="#0d6b4a")
    ax.add_patch(FancyBboxPatch((0.25, 0.2), 6.9, 1.2, boxstyle="round,pad=0.05", fc="#fdeee8", ec=ORANGE, lw=1.5))
    ax.text(3.7, 0.8, "Action Intent Schema: the producer states validity\nand preconditions; the XAIR runtime rechecks versions\nor commits atomically in the store", ha="center", va="center",
            fontsize=9, color=INK)
    # --- right: pause injection offsets (submission to pause write) at which half or more of the pauses escaped a
    # check on the replica, per testbed, and the latest escape observed (ranges stated in the paper)
    bx = fig.add_axes([0.73, 0.22, 0.25, 0.46])
    rows = [("Containerized", 6, 16, "6\u201316 ms"), ("FPGA controller", 10, 30, "10\u201330 ms"),
            ("LAN", 20, 40, "20\u201340 ms"), ("Wide area", 160, 200, "160\u2013200 ms")]
    ys = (3, 2, 1, 0)
    for yi, (lab, lo, hi, txt) in zip(ys, rows):
        bx.barh(yi, hi - lo, left=lo, height=0.5, color=ORANGE)
        if lab == "Wide area":
            bx.text(lo / 1.15, yi, txt, va="center", ha="right", fontsize=11, color=INK)
        else:
            bx.text(hi * 1.15, yi, txt, va="center", ha="left", fontsize=11, color=INK)
    bx.plot([280], [0], "o", color=RED, ms=7)
    bx.text(280, 0.42, "280 ms", ha="center", fontsize=11, color=RED)
    bx.set_xscale("log"); bx.set_xlim(3, 600); bx.set_ylim(-0.6, 3.6)
    bx.set_xticks([3, 10, 30, 100, 300], ["3", "10", "30", "100", "300"])
    bx.xaxis.set_minor_locator(matplotlib.ticker.NullLocator())
    bx.set_yticks(ys, [r[0] for r in rows], fontsize=11.5, color=INK)
    bx.set_xlabel("pause injected after submission [ms]", fontsize=11, color=MUTED)
    for sp in ("top", "right"):
        bx.spines[sp].set_visible(False)
    for sp in ("left", "bottom"):
        bx.spines[sp].set_color(MUTED)
    bx.tick_params(colors=MUTED, labelsize=11)
    bx.xaxis.grid(True, color=GRID); bx.set_axisbelow(True)
    fig.text(0.63, 0.86, "Pauses that escaped a check on a replica:\nbars, half or more escaped; dot, latest escape.\n"
             "A check in the controller's scan let none escape.", fontsize=9.5, color=MUTED, va="top")
    a.out.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(a.out, dpi=400)
    print("wrote", a.out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
