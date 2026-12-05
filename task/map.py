#!/usr/bin/env python3
"""A task's change map (.task/map.json): what the change touches and what depends on what.

nodes: {id, kind, label, summary, status, link}; edges: {from, to} = "from depends on to" (drawn from ──> to).
Status: planned | doing | done | failed; on display, every node that depends (directly or not) on a failed
node shows as blocked. Writes are atomic (tmp + rename); `task` holds the lock around them.

usage: map.py FILE add-node ID KIND LABEL [--summary S] [--link L] [--status ST]
       map.py FILE add-edge FROM TO
       map.py FILE set NODE STATUS
       map.py FILE render [--cols N] [--title T] [--no-color]
       map.py FILE order [--json]
       map.py FILE mermaid
       map.py FILE show
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

KINDS = ["external", "service", "data", "flag", "test", "api"]
STATUSES = ["planned", "doing", "done", "failed"]
OLD_STATUS = {"planejado": "planned", "fazendo": "doing", "feito": "done", "falhou": "failed", "bloqueado": "blocked"}
norm = lambda s: OLD_STATUS.get(s, s)  # maps written before the panels went English (2026-11-30) still read
GLYPH = {"planned": "○", "doing": "◐", "done": "●", "failed": "✗", "blocked": "⊘"}
COLOR = {  # same family as the board's role colors
    "planned": "\033[38;2;107;107;107m",
    "doing": "\033[1;38;2;255;192;102m",
    "done": "\033[38;2;152;195;121m",
    "failed": "\033[1;38;2;244;71;71m",
    "blocked": "\033[38;2;198;120;221m",
}
MERMAID_CLASS = {
    "planned": "fill:#3a3a3a,stroke:#6b6b6b,color:#d0d0d0",
    "doing": "fill:#ffc066,stroke:#b38640,color:#000",
    "done": "fill:#98c379,stroke:#5f8a46,color:#000",
    "failed": "fill:#f44747,stroke:#a02f2f,color:#fff",
    "blocked": "fill:#c678dd,stroke:#8a4f9c,color:#fff",
}
RESET = "\033[0m"
ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]*$")


def die(msg):
    print(f"task: {msg}", file=sys.stderr)
    sys.exit(1)


def load(path):
    if not os.path.exists(path):
        return {"nodes": [], "edges": []}
    with open(path) as f:
        m = json.load(f)
    m.setdefault("nodes", [])
    m.setdefault("edges", [])
    for n in m["nodes"]:
        n["status"] = norm(n.get("status", "planned"))
    return m


def save(path, m):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", prefix=".map.")
    with os.fdopen(fd, "w") as f:
        json.dump(m, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp, path)


def node(m, nid):
    for n in m["nodes"]:
        if n["id"] == nid:
            return n
    die(f"no node '{nid}' in the map (task map <id> add-node first)")


def deps(m):  # id -> [ids it depends on], in edge order
    d = {n["id"]: [] for n in m["nodes"]}
    for e in m["edges"]:
        d.setdefault(e["from"], []).append(e["to"])
    return d


def reaches(m, a, b):  # does a depend on b, directly or not?
    d, seen, todo = deps(m), set(), [a]
    while todo:
        x = todo.pop()
        if x == b:
            return True
        if x not in seen:
            seen.add(x)
            todo.extend(d.get(x, []))
    return False


def effective(m):  # id -> status shown (blocked for anything depending on a failed node)
    st = {n["id"]: n.get("status", "planned") for n in m["nodes"]}
    failed = [i for i, s in st.items() if s == "failed"]
    out = dict(st)
    for i in st:
        if st[i] != "failed" and any(reaches(m, i, f) for f in failed):
            out[i] = "blocked"
    return out


def order(m):  # dependencies first (Kahn); ties keep the order the nodes were added
    d = deps(m)
    ids = [n["id"] for n in m["nodes"]]
    done, out = set(), []
    while len(out) < len(ids):
        ready = [i for i in ids if i not in done and all(x in done for x in d.get(i, []))]
        if not ready:  # a cycle (add-edge refuses them; hand-edited files may still have one)
            ready = [i for i in ids if i not in done][:1]
        for i in ready:
            done.add(i)
            out.append(i)
    return out


def clean(s, n=None):
    s = re.sub(r"[;{}\[\]|\\#]", " ", s or "").strip()
    s = re.sub(r"\s+", " ", s)
    if n and len(s) > n:
        s = s[: n - 1] + "…"
    return s


def width(lines):
    return max((len(l) for l in lines), default=0)


def graph_easy():
    exe = os.environ.get("TASK_GRAPH_EASY") or shutil.which("graph-easy")
    env = dict(os.environ)
    if not exe:
        base = os.path.expanduser("~/.local/perl5")
        cand = os.path.join(base, "bin", "graph-easy")
        if os.path.exists(cand):
            exe = cand
            env["PERL5LIB"] = os.path.join(base, "lib", "perl5") + (":" + env["PERL5LIB"] if env.get("PERL5LIB") else "")
    return exe, env


def chart(m, eff, flow):
    exe, env = graph_easy()
    if not exe or not m["nodes"]:
        return None
    src = [f"graph {{ flow: {flow}; }}"]
    for n in m["nodes"]:
        src.append(f"[ {n['id']} ] {{ label: {GLYPH[eff[n['id']]]} {clean(n['label'], 22)}; }}")
    for e in m["edges"]:
        src.append(f"[ {e['from']} ] --> [ {e['to']} ]")
    try:
        r = subprocess.run([exe, "--as=boxart"], input="\n".join(src) + "\n", capture_output=True, text=True,
                           env=env, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if r.returncode != 0:
        return None
    lines = r.stdout.rstrip("\n").split("\n")
    while lines and not lines[0].strip():
        lines.pop(0)
    return [l.rstrip() for l in lines]


def paint(lines, m, eff, color):
    if not color:
        return lines
    labels = {}
    for n in m["nodes"]:
        labels[f"{GLYPH[eff[n['id']]]} {clean(n['label'], 22)}"] = COLOR[eff[n["id"]]]
    if not labels:
        return lines
    rx = re.compile("|".join(re.escape(k) for k in sorted(labels, key=len, reverse=True)))
    return [rx.sub(lambda x: labels[x.group(0)] + x.group(0) + RESET, l) for l in lines]


def cmd_render(m, a):
    cols = a.cols or shutil.get_terminal_size((100, 40)).columns
    rows = a.lines or 10000  # the chart must fit the pane: width and height (title + chart + a blank line)
    eff = effective(m)
    color = not a.no_color
    D = "\033[38;2;107;107;107m" if color else ""
    R = RESET if color else ""
    out = []
    if a.title:
        out.append(a.title)
    if not m["nodes"]:
        out.append(f"{D}empty map: the implementer builds it in plan (task map <id> add-node / add-edge){R}")
        print("\n".join(out))
        return
    lines = None
    for flow in ("east", "south"):
        c = chart(m, eff, flow)
        if c is not None and width(c) <= cols and len(c) + 2 <= rows:
            lines = c
            break
    if lines is None:
        exe, _ = graph_easy()
        out.append(f"{D}(small pane: work order){R}" if exe else
                   f"{D}(graph-easy not found: work order only){R}")
    else:
        out += paint(lines, m, eff, color)
    out.append("")
    byid = {n["id"]: n for n in m["nodes"]}
    for k, i in enumerate(order(m), 1):
        n, s = byid[i], eff[i]
        g = (COLOR[s] if color else "") + GLYPH[s] + R
        line = f"{k:>2} {g} {clean(n['label'])}"
        if n.get("summary"):
            line += f"{D} — {n['summary']}{R}"
        out.append(line)
    out.append(D + "  ".join(f"{GLYPH[s]} {s}" for s in GLYPH) + "   A ──> B: A depends on B" + R)
    # long summaries are cut at the pane's width (colors do not count)
    vis = lambda s: len(re.sub(r"\033\[[0-9;]*m", "", s))
    final = []
    for l in out:
        if vis(l) > cols:
            plain = re.sub(r"\033\[[0-9;]*m", "", l)
            l = plain[: cols - 1] + "…"
        final.append(l)
    print("\n".join(final))


def cmd_mermaid(m):
    eff = effective(m)
    mid = lambda i: re.sub(r"[^A-Za-z0-9_]", "_", i)
    q = lambda s: (s or "").replace('"', "#quot;")
    print("flowchart LR")
    for n in m["nodes"]:
        print(f'  {mid(n["id"])}["{q(GLYPH[eff[n["id"]]] + " " + n["label"])}"]:::{eff[n["id"]]}')
    for e in m["edges"]:
        print(f"  {mid(e['from'])} --> {mid(e['to'])}")
    for n in m["nodes"]:
        if n.get("link"):
            print(f'  click {mid(n["id"])} "{q(n["link"])}"')
    for s, style in MERMAID_CLASS.items():
        print(f"  classDef {s} {style}")


def main():
    if len(sys.argv) < 3:
        die("usage: map.py FILE add-node|add-edge|set|render|order|mermaid|show …")
    path, cmd, rest = sys.argv[1], sys.argv[2], sys.argv[3:]
    m = load(path)
    p = argparse.ArgumentParser(prog=f"task map <id> {cmd}")
    if cmd == "add-node":
        p.add_argument("id"); p.add_argument("kind", choices=KINDS); p.add_argument("label")
        p.add_argument("--summary", default=""); p.add_argument("--link", default="")
        p.add_argument("--status", default="planned", type=norm, choices=STATUSES)
        a = p.parse_args(rest)
        if not ID_RE.match(a.id):
            die(f"node id '{a.id}': letters, digits, - and _ only")
        if any(n["id"] == a.id for n in m["nodes"]):
            die(f"node '{a.id}' already in the map")
        m["nodes"].append({"id": a.id, "kind": a.kind, "label": a.label, "summary": a.summary,
                           "status": a.status, "link": a.link})
        save(path, m)
    elif cmd == "add-edge":
        p.add_argument("frm", metavar="from"); p.add_argument("to")
        a = p.parse_args(rest)
        node(m, a.frm); node(m, a.to)
        if a.frm == a.to:
            die("a node cannot depend on itself")
        if any(e["from"] == a.frm and e["to"] == a.to for e in m["edges"]):
            return
        if reaches(m, a.to, a.frm):
            die(f"'{a.to}' already depends on '{a.frm}': this edge would make a cycle")
        m["edges"].append({"from": a.frm, "to": a.to})
        save(path, m)
    elif cmd == "set":
        p.add_argument("node"); p.add_argument("status", type=norm, choices=STATUSES)
        a = p.parse_args(rest)
        node(m, a.node)["status"] = a.status
        save(path, m)
    elif cmd == "render":
        p.add_argument("--cols", type=int, default=0); p.add_argument("--lines", type=int, default=0)
        p.add_argument("--title", default="")
        p.add_argument("--no-color", action="store_true")
        cmd_render(m, p.parse_args(rest))
    elif cmd == "order":
        p.add_argument("--json", action="store_true")
        a = p.parse_args(rest)
        eff, byid = effective(m), {n["id"]: n for n in m["nodes"]}
        ids = order(m)
        if a.json:
            print(json.dumps([dict(byid[i], shown=eff[i]) for i in ids], ensure_ascii=False))
        else:
            for k, i in enumerate(ids, 1):
                print(f"{k}. {i} [{eff[i]}] {byid[i]['label']}")
    elif cmd == "mermaid":
        cmd_mermaid(m)
    elif cmd == "lang-en":  # one-off: rewrite Portuguese statuses in English (load already normalizes)
        p.add_argument("--apply", action="store_true")
        a = p.parse_args(rest)
        raw = json.load(open(path)) if os.path.exists(path) else {"nodes": []}
        old = [n["id"] for n in raw.get("nodes", []) if n.get("status") in OLD_STATUS]
        print(len(old))
        if old and a.apply:
            save(path, m)
    elif cmd == "show":
        eff = effective(m)
        print(json.dumps(dict(m, nodes=[dict(n, shown=eff[n["id"]]) for n in m["nodes"]]), ensure_ascii=False))
    else:
        die(f"task map: unknown command '{cmd}'")


if __name__ == "__main__":
    main()
