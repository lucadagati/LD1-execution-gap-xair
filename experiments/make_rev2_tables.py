#!/usr/bin/env python3
"""Tables and number macros for the model-checking, hardware-controller and language-model experiments.

Reads formal/results.csv (TLC), hwplc/{pause,aba*}/c*/e4_hwplc.csv (E4-HW, E4-HW-ABA) and e1_llm/e1_llm.csv
(E1-llm) from experiments/results/ when a local campaign exists, otherwise from the published copy in
data/execution-gap/; writes numbers_rev2.tex, tab_tla.tex, tab_hw.tex and tab_llm.tex
into --out (the manuscript's generated/ directory). Nothing in these tables is typed by hand.
"""
from __future__ import annotations

import argparse
import csv
import statistics
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


PUBLISHED_ONLY = False


def results(rel: str) -> Path:
    """Local campaign output if present (unless --published), else the published per-trial data in data/execution-gap."""
    local = ROOT / "experiments/results" / rel
    return local if local.exists() and not PUBLISHED_ONLY else ROOT / "data/execution-gap" / rel
WORDS = {"0": "Zero", "1": "One", "2": "Two", "3": "Three", "4": "Four", "5": "Five", "6": "Six", "7": "Seven",
         "8": "Eight", "9": "Nine"}


def mname(s: str) -> str:
    return "".join(WORDS.get(c, c) for c in s if c.isalnum())


def rng(vals: list[float], fmt: str = "{:.0f}") -> str:
    lo, hi = min(vals), max(vals)
    a, b = fmt.format(lo), fmt.format(hi)
    return a if a == b else f"{a}--{b}"


def wilson_hi0(n: int) -> float:
    return 100 * 3.8415 / (n + 3.8415)


PATHS = [("xair", "openplc_plain", "optimistic, unconditional"), ("xair_atomic", "openplc_plain", "atomic, unconditional"),
         ("xair", "openplc_predicate", "optimistic, controller-local interlock"),
         ("xair_atomic", "openplc_predicate", "atomic, controller-local interlock"),
         ("xair", "openplc_conditional", "optimistic, version-conditional"),
         ("xair_atomic", "openplc_conditional", "atomic, version-conditional")]


def hist(r: dict) -> int:
    """History violation judged by the controller's pause counter (hwplc v3); the version-based judgment otherwise."""
    v = r.get("history_violation_ind", "")
    return int(v) if v != "" else int(r["history_violation"])


def hw_sweep(out: Path, macros: dict) -> None:
    """Pause--resume pairs over gaps and scan periods: one row per (scan, gap)."""
    base = results("hwplc")
    cfg = []
    for d in sorted(base.iterdir()):
        if not d.name.startswith("aba"):
            continue
        scan = 1 if "scan1ms" in d.name else 10
        for p in sorted(d.glob("c*/e4_hwplc.csv")):
            rows = list(csv.DictReader(open(p)))
            gap = float(next(r["aba_gap_ms"] for r in rows if r["aba_gap_ms"]))
            cfg.append((scan, gap, rows))
    keys = sorted({(s, g) for s, g, _ in cfg}, key=lambda k: (-k[0], k[1]))
    lines, agree, total = [], 0, 0
    for scan, gap in keys:
        cs = [rows for s, g, rows in cfg if (s, g) == (scan, gap)]
        cells = []
        for m, a in (("xair", "openplc_plain"), ("xair_atomic", "openplc_plain"), ("xair", "openplc_predicate"),
                     ("xair_atomic", "openplc_predicate"), ("xair", "openplc_conditional"), ("xair_atomic", "openplc_conditional")):
            inj = [r for rows in cs for r in rows if r["mode"] == m and r["actuator"] == a and r["inject"] == "1"]
            cells.append(f"{sum(hist(r) for r in inj)}/{len(inj)}")
            for r in inj:
                if r.get("history_violation_ind", "") != "":
                    total += 1
                    agree += int(int(r["history_violation_ind"]) == int(r["history_violation"]))
        lines.append(f"{scan} & {gap:g} & {len(cs)} & " + " & ".join(cells) + " \\\\ \\genrule")
    if lines:
        lines[-1] = lines[-1].replace(" \\genrule", "")
    (out / "tab_hw_sweep.tex").write_text("\n".join(lines) + "\n")
    macros["HwSweepRows"] = str(len(keys))
    macros["HwHistAgree"] = f"{agree}/{total}" if total else "--"


def hw(out: Path, macros: dict) -> None:
    base = results("hwplc")
    EVS = ("pause", "aba", "aba_scan1ms")
    camps = {ev: sorted((base / ev).glob("c*/e4_hwplc.csv")) for ev in EVS}
    rows = {ev: [list(csv.DictReader(open(p))) for p in ps] for ev, ps in camps.items()}
    macros["HwCampaigns"] = str(len(rows["pause"]))
    macros["HwAbaCampaigns"] = str(len(rows["aba"]))
    macros["HwAbaFastCampaigns"] = str(len(rows["aba_scan1ms"]))
    lines = []
    for m, a, label in PATHS:
        cells = []
        for ev in EVS:
            inj = [[r for r in c if r["mode"] == m and r["actuator"] == a and r["inject"] == "1"] for c in rows[ev]]
            ctl = [[r for r in c if r["mode"] == m and r["actuator"] == a and r["inject"] == "0"] for c in rows[ev]]
            n = sum(len(x) for x in inj)
            k = sum(int(r["stale_effect"]) for x in inj for r in x)
            cells.append(f"{k}/{n}" if n else "--")
            if ev.startswith("aba"):
                h = sum(hist(r) for x in inj for r in x)
                cells.append(f"{h}/{n}" if n else "--")
            ce = sum(int(r["executed"]) for x in ctl for r in x)
            cn = sum(len(x) for x in ctl)
            macros[f"Hw{mname(ev + m + a)}Ctl"] = f"{ce}/{cn}"
            if not n:
                for suf in ("Stale", "StalePct", "Hist"):
                    macros[f"Hw{mname(ev + m + a)}{suf}"] = "--"
            if n:
                macros[f"Hw{mname(ev + m + a)}Stale"] = f"{k}/{n}"
                per = [100 * sum(int(r['stale_effect']) for r in x) / len(x) for x in inj if x]
                macros[f"Hw{mname(ev + m + a)}StalePct"] = rng(per)
                if ev.startswith("aba"):
                    macros[f"Hw{mname(ev + m + a)}Hist"] = f"{h}/{n}"
                    hp = [100 * sum(hist(r) for r in x) / len(x) for x in inj if x]
                    macros[f"Hw{mname(ev + m + a)}HistPct"] = rng(hp)
        lines.append(f"{label} & " + " & ".join(cells) + " \\\\ \\genrule")
    if lines:
        lines[-1] = lines[-1].replace(" \\genrule", "")
    (out / "tab_hw.tex").write_text("\n".join(lines) + "\n")
    # zero-count upper bound per release path (pause campaigns)
    npath = sum(1 for c in rows["pause"] for r in c if r["mode"] == "xair" and r["actuator"] == "openplc_predicate" and r["inject"] == "1")
    macros["HwPathN"] = str(npath)
    macros["HwZeroUpper"] = f"{wilson_hi0(npath):.1f}"
    # escape offsets of unconditional commands, pooled over campaigns and both release modes
    by = defaultdict(lambda: [0, 0])
    for c in rows["pause"]:
        for r in c:
            if r["actuator"] == "openplc_plain" and r["inject"] == "1":
                b = by[float(r["inject_offset_ms"])]
                b[0] += int(r["stale_effect"]); b[1] += 1
    half = [o for o, (k, n) in sorted(by.items()) if n and k / n >= 0.5]
    anyo = [o for o, (k, n) in sorted(by.items()) if k]
    macros["HwHalfFrom"], macros["HwHalfTo"] = (f"{min(half):.0f}", f"{max(half):.0f}") if half else ("--", "--")
    macros["HwAnyTo"] = f"{max(anyo):.0f}" if anyo else "--"
    with open(out / "hw_offsets.csv", "w") as f:
        f.write("offset_ms,stale,n\n" + "".join(f"{o:g},{k},{n}\n" for o, (k, n) in sorted(by.items())))
    e2e = [float(r["e2e_latency_ms"]) for c in rows["pause"] for r in c if r["inject"] == "0"]
    macros["HwEtoEMed"] = f"{statistics.median(e2e):.0f}" if e2e else "--"
    for ev, key in (("aba", "HwAbaGap"), ("aba_scan1ms", "HwAbaFastGap")):
        gaps = sorted({r["aba_gap_ms"] for c in rows[ev] for r in c if r["aba_gap_ms"]})
        macros[key] = gaps[0].split(".")[0] if gaps else "--"
    for ev, key in (("aba", "HwAbaN"), ("aba_scan1ms", "HwAbaFastN")):
        macros[key] = str(sum(1 for c in rows[ev] for r in c if r["mode"] == "xair" and r["actuator"] == "openplc_predicate" and r["inject"] == "1"))


def tla(out: Path, macros: dict) -> None:
    p = ROOT / "formal/results.csv"
    rows = list(csv.DictReader(open(p)))
    name = {"plain": "unconditional", "interlock": "interlock", "vcc": "version-conditional"}
    groups: dict = {}
    eff = [r for r in rows if r["invariant"] == "NoEffect"]
    macros["TlaEffectReach"] = f"{sum(r['holds'] == 'no' for r in eff)}/{len(eff)}" if eff else "--"
    rows = [r for r in rows if r["invariant"] != "NoEffect"]
    for r in rows:
        gw = r.get("gripper_writes", "0") or "0"
        if r["bypass"] == "TRUE":
            cond = "C1/C2 violated: write without version"
        elif r["vmod"] != "100":
            cond = f"C4 violated: versions modulo {r['vmod']}"
        elif r["splitscan"] == "TRUE":
            cond = "C5 violated: check and act in two steps"
        elif r.get("splitrepl") == "TRUE":
            cond = "C3 violated: version reaches the replica before its state"
        elif r.get("sampled") == "TRUE":
            cond = "replica skips updates (polling bridge), C1--C5 hold"
        elif gw != "0":
            cond = "second owner (gripper), C1--C5 hold"
        else:
            cond = "C1--C5 hold"
        key = (name[r["cmd"]], r["gate"], cond)
        g = groups.setdefault(key, {})
        cell = "holds" if r["holds"] == "yes" else f"violated ({r['trace_len']})"
        g[r["invariant"]] = (cell, int(r["distinct"] or 0))
    lines = []
    for (cmd, gate, cond), g in groups.items():
        se = g.get("NoStaleEffect", ("--", 0))[0]
        hv = g.get("NoHistoryViolation", ("--", 0))[0]
        bo = g.get("NoStaleEffectBothOwners", ("--", 0))[0]
        st = " / ".join(str(g[k][1]) for k in ("NoStaleEffect", "NoHistoryViolation", "NoStaleEffectBothOwners") if k in g)
        lines.append(f"{cmd} & {gate} & {cond} & {se} & {hv} & {bo} & {st} \\\\ \\genrule")
    if lines:
        lines[-1] = lines[-1].replace(" \\genrule", "")
    (out / "tab_tla.tex").write_text("\n".join(lines) + "\n")
    macros["TlaConfigs"] = str(len(groups))
    macros["TlaMaxDistinct"] = str(max(int(r["distinct"] or 0) for r in rows))
    macros["TlaToggles"] = rows[0]["maxtoggles"]


LLM_PATHS = [("direct", "direct release"), ("naive", "freshness only"), ("xair", "XAIR"),
             ("xair_policy", "XAIR + policy"), ("naive_opwin", "freshness only"), ("xair_opwin", "XAIR"),
             ("xair_policy_opwin", "XAIR + policy")]


def llm(out: Path, macros: dict) -> None:
    p = results("e1_llm/e1_llm.csv")
    if not p.exists():
        (out / "tab_llm.tex").write_text("(pending) & & & & \\\\\n")
        (out / "tab_llm_models.tex").write_text("(pending) & & & & & & & & \\\\\n")
        for k in ("LlmModelA", "LlmModelB", "LlmModels", "LlmllamaThreeOneEightbExcl", "LlmqwenTwoFiveOneFourbinstructExcl"):
            macros[k] = "--"
        return
    rows = list(csv.DictReader(open(p)))
    models = list(dict.fromkeys(r["model"] for r in rows))
    mlines = []
    for mo in models:
        sub = [r for r in rows if r["model"] == mo]
        trials = {}
        for r in sub:
            trials.setdefault(r["trial"], r)
        tr = list(trials.values())
        inf = [float(t["inference_ms"]) for t in tr]
        res = [t for t in tr if t["action"] == "RESUME"]
        decl = sum(int(t["declares_line_state"]) for t in res)
        grip = sum(int(t["declares_gripper"]) for t in res)
        closed = [t for t in tr if t["admissible_context"] == "0"]
        wrong = sum(1 for t in closed if t["action"] == "RESUME")
        winshort = sum(1 for t in res if t["window_ms"] not in ("", None) and _f(t["window_ms"]) < float(t["inference_ms"]))
        wins = [_f(t["window_ms"]) for t in res if t["window_ms"] not in ("", None)]
        subm = [r for r in sub if r.get("path")]
        excl = sum(1 for r in subm if r.get("truth") == "excluded")
        mlines.append(" & ".join([mo.replace("_", "\\_"), f"{statistics.median(inf)/1000:.1f}",
                                  f"{sorted(inf)[int(0.95 * (len(inf) - 1))]/1000:.1f}", f"{len(res)}/{len(tr)}",
                                  f"{decl}/{len(res)}", f"{grip}/{len(res)}",
                                  f"{winshort}/{len(res)}", f"{wrong}/{len(closed)}", f"{excl}/{len(subm)}"]) + " \\\\ \\genrule")
        m = mname(mo)
        macros[f"Llm{m}Decl"] = f"{decl}/{len(res)}"
        macros[f"Llm{m}Omit"] = f"{len(res) - decl} of {len(res)}"
        macros[f"Llm{m}DeclPct"] = f"{100 * decl / len(res):.0f}" if res else "--"
        macros[f"Llm{m}Grip"] = f"{grip}/{len(res)}"
        macros[f"Llm{m}Resume"] = f"{len(res)}/{len(tr)}"
        macros[f"Llm{m}InfMed"] = f"{statistics.median(inf)/1000:.1f}"
        macros[f"Llm{m}WinShort"] = f"{winshort}/{len(res)}"
        macros[f"Llm{m}WinMed"] = f"{statistics.median(wins)/1000:.0f}" if wins else "--"
        macros[f"Llm{m}Wrong"] = f"{wrong}/{len(closed)}"
        macros[f"Llm{m}Excl"] = f"{excl}/{len(subm)}"
        wr = [r for r in sub if r.get("path") == "xair_policy_opwin" and r["admissible_context"] == "0"]
        macros[f"Llm{m}WrongRel"] = f"{sum(int(r['released']) for r in wr)}/{len(wr)}"
    plines = []
    for path, label in LLM_PATHS:
        cells = [label, "integrator" if path.endswith("_opwin") or path == "direct" and False else ("--" if path == "direct" else "model")]
        for mo in models:
            sub = [r for r in rows if r["model"] == mo]
            ob = [r for r in sub if r.get("path") == path and r.get("truth") == "obsolete" and r["admissible_context"] == "1"]
            va = [r for r in sub if r.get("path") == path and r.get("truth") == "valid" and r["admissible_context"] == "1"]
            k = sum(int(r["released"]) for r in ob)
            f = sum(1 - int(r["released"]) for r in va)
            cells += [f"{k}/{len(ob)}", f"{f}/{len(va)}"]
            macros[f"Llm{mname(mo)}{mname(path)}Ser"] = f"{k}/{len(ob)}"
            macros[f"Llm{mname(mo)}{mname(path)}Fpr"] = f"{f}/{len(va)}"
        plines.append(" & ".join(cells) + " \\\\ \\genrule")
    for ls in (mlines, plines):
        if ls:
            ls[-1] = ls[-1].replace(" \\genrule", "")
    (out / "tab_llm_models.tex").write_text("\n".join(mlines) + "\n")
    (out / "tab_llm.tex").write_text("\n".join(plines) + "\n")
    macros["LlmModels"] = str(len(models))
    for key, mo in zip(("LlmModelA", "LlmModelB"), models):
        macros[key] = mo.replace("_", "\\_")
    macros["LlmModelNames"] = " and ".join(mo.replace("_", "\\_") for mo in models)
    macros["LlmInfRange"] = rng([statistics.median([float(r["inference_ms"]) for r in rows if r["model"] == mo]) / 1000
                                 for mo in models], "{:.1f}")


def _f(x) -> float:
    try:
        return float(x)
    except (TypeError, ValueError):
        return 0.0


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(ROOT / "journal/generated"))
    ap.add_argument("--published", action="store_true", help="read only data/execution-gap, never experiments/results")
    args = ap.parse_args()
    global PUBLISHED_ONLY
    PUBLISHED_ONLY = args.published
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    macros: dict = {}
    tla(out, macros)
    hw(out, macros)
    hw_sweep(out, macros)
    llm(out, macros)
    (out / "numbers_rev2.tex").write_text("".join(f"\\newcommand{{\\Rtwo{k}}}{{{v}}}\n" for k, v in sorted(macros.items())))
    if not args.published:
        for k, v in sorted(macros.items()):
            print(k, v)


if __name__ == "__main__":
    main()
