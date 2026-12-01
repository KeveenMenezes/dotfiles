#!/usr/bin/env python3
"""The task cycle drawn as an ∞ in braille, and the stage history with totals (spec §8).

usage: loop.py draw STAGE ROUNDS [--cols N]    the ∞ with the current stage's arc in its color, the rest dim
       loop.py history STATE.json [--json]     every stage change, and the time spent per stage
"""
import json, math, sys, time

STAGES = ["plan", "dev", "review", "test", "docs", "pr"]
COLOR = ["\033[38;2;198;120;221m", "\033[38;2;41;184;219m", "\033[38;2;255;192;102m",
         "\033[38;2;152;195;121m", "\033[38;2;86;182;194m", "\033[38;2;229;192;123m"]
DIM, BOLD, R = "\033[38;2;80;80;80m", "\033[1m", "\033[0m"
BITS = {(0, 0): 0x1, (0, 1): 0x2, (0, 2): 0x4, (1, 0): 0x8, (1, 1): 0x10, (1, 2): 0x20, (0, 3): 0x40, (1, 3): 0x80}


def draw(stage, rounds, cols):
    w = max(16, min(cols - 2, 44))  # characters
    h = max(4, w // 5)              # rows (braille: 2×4 dots per character)
    W, H = w * 2, h * 4
    cells = {}  # (cx, cy) -> [bits, stage index or None]
    cur = STAGES.index(stage) if stage in STAGES else -1
    n = 1400
    for i in range(n):
        t = 2 * math.pi * i / n
        # the ∞ (lemniscate of Gerono, lying down): left lobe plan → dev → review, right lobe test → docs → pr
        x = (math.cos(t + math.pi / 2) * -1 + 1) / 2 * (W - 1)
        y = (math.sin(2 * (t + math.pi / 2)) / 2 + 0.5) * (H - 1)
        k = int(i * 6 / n)  # which stage this sixth of the curve belongs to
        cx, cy = int(x) // 2, int(y) // 4
        c = cells.setdefault((cx, cy), [0, None])
        c[0] |= BITS[(int(x) % 2, int(y) % 4)]
        if k == cur:
            c[1] = k
    lines = []
    for cy in range(h):
        line = ""
        for cx in range(w):
            bits, k = cells.get((cx, cy), [0, None])
            ch = chr(0x2800 + bits) if bits else " "
            line += (BOLD + COLOR[k] + ch + R) if k is not None else (DIM + ch + R if bits else ch)
        lines.append(line.rstrip())
    if rounds:
        lines.append(" " * (w // 2 - 2) + f"{DIM}round {rounds}{R}")
    return lines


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
    if sys.argv[1] == "draw":
        stage, rounds = sys.argv[2], int(sys.argv[3] or 0)
        cols = int(sys.argv[sys.argv.index("--cols") + 1]) if "--cols" in sys.argv else 40
        print("\n".join(draw(stage, rounds, cols)))
    elif sys.argv[1] == "history":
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
