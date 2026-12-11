#!/usr/bin/env python3
r"""Choose `hi` and `lo` for a decision backend FROM THE DATA and from what each mistake costs.

evaluate.py shows one (hi, lo) pair and a single-threshold sweep. This script tries every pair on a
grid and prices the outcome:

  cost = FP * cost_hidden_bug          (a real bug auto-labelled flaky: it reaches production)
       + FN * cost_wasted_dev          (a flaky test auto-labelled real: someone debugs nothing)
       + H  * cost_human_review        (each case sent to a human)

and prints the cheapest pairs, with precision, recall and the human-review share.

Run it from the ai-devex folder (it imports decision/classify.py and decision/evaluate.py):

  python C:\Workspace\aiops-training\heyjobs-labs\day31\band_sweep.py --backend heuristic `
      --cost-hidden-bug 400 --cost-wasted-dev 40 --cost-human 5

The default costs are EXAMPLES (euros or minutes, any unit, as long as all three use the same one).
Write your own and say where they come from. Written for the heyjobs-labs notes, not part of the course.
"""
import argparse
import json
import os
import sys

sys.path.insert(0, os.path.join(os.getcwd(), "decision"))
try:
    import classify  # noqa: E402
    import evaluate  # noqa: E402
except ImportError:
    sys.exit("run this from the ai-devex folder (it needs decision\\classify.py and decision\\evaluate.py)")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--data", default=os.path.join("decision", "dataset.jsonl"))
    ap.add_argument("--backend", default="heuristic", choices=sorted(classify.BACKENDS))
    ap.add_argument("--cost-hidden-bug", type=float, default=400.0)
    ap.add_argument("--cost-wasted-dev", type=float, default=40.0)
    ap.add_argument("--cost-human", type=float, default=5.0)
    ap.add_argument("--top", type=int, default=8)
    a = ap.parse_args(argv)

    rows = [json.loads(line) for line in open(a.data, encoding="utf-8")]
    probs = [classify.BACKENDS[a.backend](r)["probability"] for r in rows]
    grid = [x / 100 for x in range(5, 100, 5)]
    results = []
    for hi in grid:
        for lo in grid:
            if lo > hi:
                continue
            m = evaluate.evaluate(rows, probs, hi, lo)
            humans = round(m["human_share"] * m["n"])
            cost = m["fp_hidden_real_bugs"] * a.cost_hidden_bug + m["auto_real_but_was_flaky"] * a.cost_wasted_dev + humans * a.cost_human
            results.append((cost, hi, lo, m, humans))
    results.sort(key=lambda r: (r[0], -r[1] + r[2]))
    print(f"backend={a.backend} n={len(rows)}  costs: hidden bug={a.cost_hidden_bug:g}  wasted dev={a.cost_wasted_dev:g}  human review={a.cost_human:g}")
    print(f"{'hi':>5} {'lo':>5} {'cost':>8} {'precision':>9} {'recall':>7} {'to human':>9} {'hidden bugs':>11} {'flaky->real':>11}")
    for cost, hi, lo, m, humans in results[: a.top]:
        print(f"{hi:5.2f} {lo:5.2f} {cost:8.0f} {evaluate.fmt(m['precision']):>9} {evaluate.fmt(m['recall']):>7} "
              f"{m['human_share']*100:8.0f}% {m['fp_hidden_real_bugs']:>11} {m['auto_real_but_was_flaky']:>11}")
    base = [r for r in results if r[1] == 0.75 and r[2] == 0.35]
    if base:
        print(f"\nfor comparison, the course default hi=0.75 lo=0.35 costs {base[0][0]:.0f}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
