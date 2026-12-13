"""task stats — token use per Claude session, to check whether the epic/task model keeps contexts small.

Reads the transcripts under <claude dir>/projects/*/*.jsonl (and their subagents/), modified in the last N
days. Per main session: where it ran (epic, task or elsewhere), which role (from session_<role> in
TASK.md / EPIC.md), calls, average and peak context per call, compactions and the subagents' share.

Context per call = input + cache read + cache write tokens of one API response: what the model re-reads on
every turn. Long sessions mixing topics show up as a high average and many compactions.

Also counts the agents' calls of `task` itself, per subcommand ("accept list", "log", "stage"…) and per role, from
the Bash tool calls in the transcripts: what is still done by hand that code could do.

Usage: task stats [--days N] [--json] [--save]   (env from bin/task: TASK_ROOTS, TASK_VAULTS, TASK_CLAUDE_DIRS)
TASK_VAULTS is colon-separated and positional to TASK_ROOTS: the notes vault of each root ("" for none), where a
migrated note lives as <vault>/tasks/<id>/<id>.md (the code stays in <root>/<id>); the vault wins.
"""
import argparse
import glob
import json
import os
import re
import sys
import time
from datetime import date, datetime

TARGETS = {"avg_ctx": 150_000, "compactions": 3, "in_task_share": 0.8, "controller_avg_ctx": 100_000}


def front_matter(path):
    fm = {}
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().split("\n")
    except OSError:
        return fm
    if not lines or lines[0] != "---":
        return fm
    for line in lines[1:]:
        if line == "---":
            break
        m = re.match(r"^([A-Za-z_]+):\s*(.*)$", line)
        if m:
            v = m.group(2).strip().strip('"')
            if v.startswith("[[") and v.endswith("]]"):  # a vault note's epic: "[[<id>]]"
                v = v[2:-2].split("|")[0]
            fm[m.group(1)] = v
    return fm


def task_status(fm):
    """active / done / closed from the stage in the front matter (an older note: its status as written)."""
    if "stage" not in fm:
        return fm.get("status", "")
    if fm.get("closed"):
        return "closed"
    return "done" if fm["stage"] in ("done", "discarded") else "active"


def notes(roots, vaults, kind):
    """-> [(id, note, note folder, code folder)] of every task (kind "task") or epic ("epic") in both layouts:
    the vault's first, then the old ones not seen (an old name left by task relink --rename is a link: skipped)."""
    out, seen = [], set()
    for i, root in enumerate(roots):
        vault = vaults[i] if i < len(vaults) else ""
        sub, old, code = ("tasks", "TASK.md", root) if kind == "task" else ("epics", "EPIC.md", os.path.join(root, "_epics"))
        if vault:
            for md in sorted(glob.glob(os.path.join(vault, sub, "*", "*.md"))):
                d = os.path.dirname(md)
                n = os.path.basename(d)
                if os.path.basename(md) == n + ".md" and (root, n) not in seen:
                    seen.add((root, n))
                    out.append((n, md, d, os.path.join(code, n)))
        for md in sorted(glob.glob(os.path.join(code, "*", old))):
            d = os.path.dirname(md)
            n = os.path.basename(d)
            if os.path.islink(d) or (root, n) in seen:
                continue
            seen.add((root, n))
            out.append((n, md, d, d))
    return out


def index_roles(roots, vaults=()):
    """session uuid -> (kind, id, role); folder -> (kind, id) (the code folder: where the sessions run)"""
    by_session, by_dir = {}, {}
    for tid, md, _, d in notes(roots, vaults, "task"):
        by_dir[d] = ("task", tid)
        for k, v in front_matter(md).items():
            for prefix in ("session_", "previous_"):
                if k.startswith(prefix) and v:
                    for sid in v.split(","):
                        by_session[sid.strip()] = ("task", tid, k[len(prefix):])
    for eid, md, _, d in notes(roots, vaults, "epic"):
        by_dir[d] = ("epic", eid)
        fm = front_matter(md)
        for sid in ",".join(filter(None, [fm.get("session_controller"), fm.get("previous_controller")])).split(","):
            if sid:
                by_session[sid.strip()] = ("epic", eid, "controller")
    return by_session, by_dir


def ts_of(d):
    t = d.get("timestamp")
    if not isinstance(t, str):
        return None
    try:
        return datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


TASK_CALL = re.compile(r"(?:^\s*|[;&|(`\n]\s*|/bin/|\b[A-Z_][A-Z0-9_]*=\S*\s+)task\s+([a-z][a-z-]*)((?:\s+[^\s;&|)`]+){0,2})")
VERB_AFTER_ID = {"accept", "review-finding", "map", "pr"}  # task accept <id|.> list → "accept list"
VERB_FIRST = {"epic"}  # task epic sync → "epic sync"


def task_calls(command):
    """The `task` subcommands one Bash command line runs: ["log", "accept list", …]."""
    out = []
    for m in TASK_CALL.finditer(command or ""):
        sub, rest = m.group(1), m.group(2).split()
        verb = None
        if sub in VERB_AFTER_ID and len(rest) >= 2:
            verb = rest[1]
        elif sub in VERB_FIRST and rest:
            verb = rest[0]
        out.append(f"{sub} {verb}" if verb and re.fullmatch(r"[a-z][a-z-]*", verb) else sub)
    return out


def usage_of(path, cutoff=0):
    """Counts only the calls (and compactions) whose own timestamp is inside the window: a long-lived transcript
    touched today no longer brings its whole history in. active_s = time between calls, gaps over 15 min left out."""
    calls = ctx_sum = peak = compactions = 0
    cwd = None
    stamps = []
    tcalls, seen_tools = {}, set()
    for line in open(path, encoding="utf-8", errors="ignore"):
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if cwd is None and isinstance(d.get("cwd"), str):
            cwd = d["cwd"]
        t = ts_of(d)
        if t is not None and t < cutoff:
            continue
        if d.get("isCompactSummary") or d.get("subtype") == "compact_boundary":
            compactions += 1
        m = d.get("message")
        for c in (m.get("content") if isinstance(m, dict) and isinstance(m.get("content"), list) else []):
            if isinstance(c, dict) and c.get("type") == "tool_use" and c.get("name") == "Bash" and c.get("id") not in seen_tools:
                seen_tools.add(c.get("id"))
                for k in task_calls((c.get("input") or {}).get("command", "")):
                    tcalls[k] = tcalls.get(k, 0) + 1
        if isinstance(m, dict) and isinstance(m.get("usage"), dict):
            u = m["usage"]
            c = u.get("input_tokens", 0) + u.get("cache_read_input_tokens", 0) + u.get("cache_creation_input_tokens", 0)
            calls += 1
            ctx_sum += c
            peak = max(peak, c)
            if t is not None:
                stamps.append(t)
    stamps.sort()
    active = sum(min(b - a, 900) for a, b in zip(stamps, stamps[1:]) if b - a <= 900)
    return {"calls": calls, "ctx_sum": ctx_sum, "peak": peak, "compactions": compactions, "cwd": cwd, "active_s": int(active),
            "task_calls": tcalls}


def place(cwd, by_dir):
    if not cwd:
        return ("other", "")
    for d, (kind, ident) in by_dir.items():
        if cwd == d or cwd.startswith(d + os.sep):
            return (kind, ident)
    return ("other", cwd.replace(os.path.expanduser("~"), "~"))


def main():
    ap = argparse.ArgumentParser(prog="task stats")
    ap.add_argument("--days", type=float, default=7)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--save", action="store_true", help="write the summary to <first task root>/_stats/<date>.json")
    a = ap.parse_args()

    pairs = list(zip(os.environ.get("TASK_ROOTS", "").split(":"),
                     os.environ.get("TASK_VAULTS", "").split(":") + [""] * 8))
    roots = [r for r, _ in pairs if r]
    vaults = [v for r, v in pairs if r]
    claude_dirs = os.environ.get("TASK_CLAUDE_DIRS", "~/.claude ~/.claude-wiipo").split()
    by_session, by_dir = index_roles(roots, vaults)
    cutoff = time.time() - a.days * 86400

    sessions, sub_ctx, seen = [], 0, set()
    for cd in claude_dirs:
        base = os.path.join(os.path.expanduser(cd), "projects")
        for f in glob.glob(os.path.join(base, "*", "*.jsonl")):
            real = os.path.realpath(f)
            if real in seen or os.path.getmtime(f) < cutoff:
                continue
            seen.add(real)
            sid = os.path.basename(f)[:-6]
            u = usage_of(f, cutoff)
            if u["calls"] == 0:
                continue
            subs = 0
            for sf in glob.glob(os.path.join(f[:-6], "subagents", "*.jsonl")):
                subs += usage_of(sf, cutoff)["ctx_sum"]
            sub_ctx += subs
            kind, ident = place(u["cwd"], by_dir)
            role = by_session.get(sid, (None, None, ""))[2]
            sessions.append({
                "session": sid, "account": os.path.basename(os.path.expanduser(cd)), "where": kind, "id": ident,
                "role": role, "calls": u["calls"], "avg_ctx": u["ctx_sum"] // u["calls"], "peak_ctx": u["peak"],
                "compactions": u["compactions"], "ctx_total": u["ctx_sum"], "subagent_ctx": subs, "cwd": u["cwd"] or "",
                "active_s": u["active_s"], "task_calls": u["task_calls"],
            })

    sessions.sort(key=lambda s: s["ctx_total"], reverse=True)
    total = sum(s["ctx_total"] for s in sessions) or 1
    calls = sum(s["calls"] for s in sessions) or 1
    in_task = [s for s in sessions if s["where"] in ("task", "epic")]
    ctl = [s for s in sessions if s["role"] == "controller"]
    tasks_md = []
    for _, md, _, _ in notes(roots, vaults, "task"):
        fm = front_matter(md)
        if task_status(fm) in ("active", "ativa"):
            txt = open(md, encoding="utf-8").read()
            m = re.search(r"^## Next step\n(.*?)(?=^## |\Z)", txt, re.S | re.M)
            # the agent's own lines only: the block between the auto markers is written by task
            own = re.sub(r"<!-- auto:start.*?<!-- auto:end -->", "", m.group(1), flags=re.S) if m else ""
            tasks_md.append(bool(own.strip()))
    # the task cycle: hours per stage (exits left out; older stage names counted as their new stage) and per task:
    # lead time build → ship, the user's gates and interventions, tokens, findings, rounds, checks skipped
    norm = {"plan": "build", "dev": "build", "docs": "build", "review": "check", "test": "check", "pr": "ship"}
    exits = {"done", "discarded", "paused", "descartada", "pausada"}
    tokens_by_task = {}
    for x in sessions:
        if x["where"] == "task":
            tokens_by_task[x["id"]] = tokens_by_task.get(x["id"], 0) + x["ctx_total"]
    cyc_tasks, per_stage, rounds, per_task = 0, {}, [], []
    for tid, md, tdir, _ in notes(roots, vaults, "task"):
        sf = os.path.join(tdir, ".task", "state.json")
        try:
            st = json.load(open(sf, encoding="utf-8"))
        except (OSError, ValueError):
            continue
        log = st.get("stage_log") or []
        if not any(e.get("stage") for e in log):
            continue
        cyc_tasks += 1
        rounds.append(st.get("rounds", 0))
        first_build = first_ship = None
        user = skipped = 0
        for i, e in enumerate(log):
            stg = norm.get(e.get("stage"), e.get("stage"))
            frm = norm.get(e.get("from"), e.get("from"))
            if e.get("by", "user") == "user":
                user += 1
            if stg == "build" and first_build is None:
                first_build = e.get("ts")
            if stg == "ship":
                first_ship = first_ship or e.get("ts")
                skipped += frm != "check"
            if not stg or stg in exits or not e.get("ts"):
                continue
            end = log[i + 1].get("ts") if i + 1 < len(log) else time.time()
            per_stage[stg] = per_stage.get(stg, 0) + max((end or e["ts"]) - e["ts"], 0)
        try:
            approvals = open(md, encoding="utf-8").read().count("plan approved by the user")
        except OSError:
            approvals = 0
        try:
            findings = json.load(open(os.path.join(tdir, ".task", "review.json"), encoding="utf-8"))
        except (OSError, ValueError):
            findings = []
        fm = front_matter(md)
        if "stage" in fm:  # the stage lives in the note's front matter (an older note: state.json's)
            st["stage"] = fm["stage"] or None
        per_task.append({
            "task": tid, "stage": norm.get(st.get("stage"), st.get("stage")), "rounds": st.get("rounds", 0),
            "lead_time_h": round((first_ship - first_build) / 3600, 1) if first_build and first_ship else None,
            "user_gates": approvals + sum(1 for e in log if norm.get(e.get("stage"), e.get("stage")) == "ship" and e.get("by", "user") == "user"),
            "user_interventions": user + approvals, "tokens": tokens_by_task.get(tid, 0),
            "findings": len(findings), "findings_blocking": sum(1 for f in findings if f.get("severity") == "blocking"),
            "checks_skipped": skipped,
        })
    by_sub, by_role = {}, {}
    for x in sessions:
        for k, n in x["task_calls"].items():
            by_sub[k] = by_sub.get(k, 0) + n
            r = by_role.setdefault(x["role"] or "other", {})
            r[k] = r.get(k, 0) + n
    in_task_sessions = [x for x in sessions if x["where"] == "task"] or [None]
    tooling = [x for x in sessions if "/dotfiles" in (x.get("cwd") or "") or (x["where"] == "epic" and x["id"].startswith("gh-dotfiles"))
               or (x["where"] == "task" and x["id"].startswith("dotfiles-"))]
    summary = {
        "date": date.today().isoformat(), "days": a.days, "sessions": len(sessions),
        "avg_ctx_per_call": sum(s["ctx_total"] for s in sessions) // calls,
        "max_compactions": max((s["compactions"] for s in sessions), default=0),
        "sessions_over_3_compactions": sum(1 for s in sessions if s["compactions"] > TARGETS["compactions"]),
        "in_task_share": round(sum(x["ctx_total"] for x in in_task) / total, 2) if sessions else 0, # by tokens
        "subagent_share": round(sub_ctx / (total + sub_ctx), 3),
        "controller_avg_ctx": (sum(s["ctx_total"] for s in ctl) // max(sum(s["calls"] for s in ctl), 1)) if ctl else None,
        "active_tasks_with_next_step": f"{sum(tasks_md)}/{len(tasks_md)}",
        "cycle": {"tasks_with_a_stage": cyc_tasks, "hours_per_stage": {k: round(v / 3600, 1) for k, v in per_stage.items()},
                  "avg_rounds": round(sum(rounds) / len(rounds), 2) if rounds else 0},
        "tasks": per_task,
        "task_calls": {
            "total": sum(by_sub.values()),
            "per_task_session": round(sum(sum(x["task_calls"].values()) for x in in_task_sessions if x) / max(len([x for x in in_task_sessions if x]), 1), 1),
            "by_subcommand": dict(sorted(by_sub.items(), key=lambda kv: -kv[1])),
            "by_role": {r: dict(sorted(v.items(), key=lambda kv: -kv[1])) for r, v in sorted(by_role.items())},
        },
        "tooling_hours": round(sum(x["active_s"] for x in tooling) / 3600, 1),
        "targets": TARGETS,
    }

    if a.save and roots:
        out = os.path.join(roots[0], "_stats")
        os.makedirs(out, exist_ok=True)
        path = os.path.join(out, f"{summary['date']}.json")
        with open(path, "w", encoding="utf-8") as f:
            json.dump({"summary": summary, "sessions": sessions}, f, indent=1)
        print(f"saved: {path}", file=sys.stderr)

    if a.json:
        json.dump({"summary": summary, "sessions": sessions}, sys.stdout, indent=1)
        print()
        return
    print(f"{'session':9} {'where':5} {'id':30} {'role':11} {'calls':>5} {'avg ctx':>8} {'peak':>6} {'comp':>4} {'subag':>6}")
    for s in sessions[:25]:
        print(f"{s['session'][:8]:9} {s['where']:5} {s['id'][-30:]:30} {s['role'] or '-':11} {s['calls']:5} "
              f"{s['avg_ctx'] / 1e3:7.0f}k {s['peak_ctx'] / 1e3:5.0f}k {s['compactions']:4} {s['subagent_ctx'] / 1e6:5.1f}M")
    t = TARGETS
    ok = lambda c: "✓" if c else "✗"
    print()
    print(f"sessions: {summary['sessions']} in {a.days:g} days")
    print(f"{ok(summary['avg_ctx_per_call'] < t['avg_ctx'])} average context per call: {summary['avg_ctx_per_call'] / 1e3:.0f}k (target < {t['avg_ctx'] // 1000}k)")
    print(f"{ok(summary['sessions_over_3_compactions'] == 0)} sessions with more than {t['compactions']} compactions: {summary['sessions_over_3_compactions']} (max {summary['max_compactions']})")
    print(f"{ok(summary['in_task_share'] >= t['in_task_share'])} context tokens in a task or epic folder: {summary['in_task_share']:.0%} (target ≥ {t['in_task_share']:.0%})")
    if summary["controller_avg_ctx"] is not None:
        print(f"{ok(summary['controller_avg_ctx'] < t['controller_avg_ctx'])} controller average context: {summary['controller_avg_ctx'] / 1e3:.0f}k (target < {t['controller_avg_ctx'] // 1000}k)")
    print(f"  subagents' share of context tokens: {summary['subagent_share']:.1%}")
    print(f"  active tasks with a Next step: {summary['active_tasks_with_next_step']}")
    c = summary["cycle"]
    print(f"  task cycle: {c['tasks_with_a_stage']} tasks with a stage · hours per stage: "
          + (" ".join(f"{k} {v}" for k, v in c["hours_per_stage"].items()) or "none") + f" · average rounds {c['avg_rounds']}")
    print(f"  tooling hours (dotfiles, the Ambiente epic): {summary['tooling_hours']}")
    tc = summary["task_calls"]
    print(f"  task calls by the agents: {tc['total']} ({tc['per_task_session']} per task session)"
          + ("" if not tc["by_subcommand"] else " · " + " ".join(f"{k} {n}" for k, n in list(tc["by_subcommand"].items())[:12])))
    for r, v in tc["by_role"].items():
        print(f"    {r:11} " + " ".join(f"{k} {n}" for k, n in list(v.items())[:8]))
    if summary["tasks"]:
        print(f"\n{'task':34} {'stage':6} {'lead h':>6} {'gates':>5} {'user':>4} {'tokens':>7} {'finds':>5} {'rounds':>6} {'skip':>4}")
        for x in sorted(summary["tasks"], key=lambda x: x["task"]):
            lt = "-" if x["lead_time_h"] is None else x["lead_time_h"]
            print(f"{x['task'][:34]:34} {str(x['stage'] or '-'):6} {lt:>6} {x['user_gates']:5} {x['user_interventions']:4} "
                  f"{x['tokens'] / 1e6:6.1f}M {x['findings']:5} {x['rounds']:6} {x['checks_skipped']:4}")


if __name__ == "__main__":
    main()
