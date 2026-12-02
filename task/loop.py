#!/usr/bin/env python3
"""The task cycle's stage history with totals (spec §8; `task cycle <id> --history`).

usage: loop.py history STATE.json [--json]     every stage change, and the time spent per stage
"""
import json, sys, time


def history(state):
    log = state.get("stage_log") or []
    now = time.time()
    rows, totals = [], {}
    for i, e in enumerate(log):
        start = e.get("ts")
        end = log[i + 1].get("ts") if i + 1 < len(log) else now
        dur = (end - start) if start and end else 0
        s = e.get("stage") or "not set"
        totals[s] = totals.get(s, 0) + max(dur, 0)
        rows.append({"at": e.get("at", ""), "from": e.get("from") or "", "stage": s, "by": e.get("by", ""),
                     "seconds": int(max(dur, 0))})
    return rows, {k: int(v) for k, v in totals.items()}


def human(s):
    if s >= 86400:
        return f"{s // 86400}d{(s % 86400) // 3600}h"
    if s >= 3600:
        return f"{s // 3600}h{(s % 3600) // 60:02d}m"
    return f"{s // 60}m"


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    if sys.argv[1] == "history":
        state = json.load(open(sys.argv[2])) if len(sys.argv) > 2 else {}
        rows, totals = history(state)
        if "--json" in sys.argv:
            print(json.dumps({"changes": rows, "totals": totals, "rounds": state.get("rounds", 0)}))
            return
        for r in rows:
            print(f"{r['at'][:16].replace('T', ' '):16}  {r['from'] or '·':>9} → {r['stage']:<10} {r['by']:<10} {human(r['seconds']):>7}")
        print("\ntime per stage: " + ("  ".join(f"{k} {human(v)}" for k, v in totals.items()) or "none")
              + f"   rounds: {state.get('rounds', 0)}")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
