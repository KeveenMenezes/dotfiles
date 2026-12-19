#!/usr/bin/env python3
"""Helpers for yazi keys (yazi/keymap.toml); run by yazi's `shell` with the selected or hovered paths.

  relpath PATH...   c r: copies the paths relative to their git repo (absolute outside one)
  to-agent PATH...  @: types `@path` for each one into the prompt of the agent of this herdr tab, without sending
  browse PATH       g b: opens the file or folder on GitHub (gh browse), on the current branch once it is pushed

Results show as yazi notifications (the notify plugin, yazi/plugins/notify.yazi).
"""
import json
import os
import shutil
import subprocess
import sys

os.environ["PATH"] = "/opt/homebrew/bin:" + os.path.expanduser("~/.local/bin") + ":" + os.environ.get("PATH", "")


def notify(text, level="info"):
    if os.environ.get("YAZI_ID") and shutil.which("ya"):
        # the plugin joins the words back (yazi splits plugin arguments at spaces)
        subprocess.run(["ya", "emit", "plugin", "notify", f"--level={level}", *text.split()], check=False)
    else:
        print(text, file=sys.stderr)


def run(cmd, cwd=None):
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None


def folder(path):
    return path if os.path.isdir(path) else os.path.dirname(path)


def repo_root(path):
    return run(["git", "-C", folder(path), "rev-parse", "--show-toplevel"])


def relpath(paths):
    out = []
    for p in paths:
        root = repo_root(p)
        out.append(os.path.relpath(p, root) if root else p)
    subprocess.run(["pbcopy"], input="\n".join(out), text=True, check=True)
    notify("copied: " + out[0] if len(out) == 1 else f"copied {len(out)} paths")


def herdr(*args):
    out = run(["herdr", *args])
    return json.loads(out)["result"] if out else None


def to_agent(paths):
    tab = os.environ.get("HERDR_TAB_ID")
    if os.environ.get("HERDR_ENV") != "1" or not tab:
        return notify("outside herdr: there is no agent to send to", "warn")
    res = herdr("pane", "list", "--workspace", os.environ.get("HERDR_WORKSPACE_ID", tab.split(":")[0]))
    agents = [p for p in (res or {}).get("panes", []) if p.get("tab_id") == tab and p.get("agent")]
    if not agents:
        return notify("no agent in this tab", "warn")
    # Claude first; among several, the one labelled controller, else the first
    agents.sort(key=lambda p: (p["agent"] != "claude", p.get("label") != "controller"))
    agent = agents[0]
    cwd = agent.get("foreground_cwd") or agent.get("cwd") or ""
    refs = []
    for p in paths:
        r = os.path.relpath(p, cwd) if cwd and (p + "/").startswith(cwd.rstrip("/") + "/") else p
        refs.append(f'@"{r}"' if " " in r else "@" + r)
    subprocess.run(["herdr", "pane", "send-text", agent["pane_id"], " ".join(refs) + " "], capture_output=True, check=True)
    # yazi closes (its zoomed pane gives the tab back), then the agent gets the focus, the paths waiting in its
    # prompt. The focus runs detached: it must outlive this yazi, and `ya emit` needs this process (not --orphan).
    subprocess.Popen(["sh", "-c", 'sleep 0.5; herdr agent focus "$0"', agent["pane_id"]],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    subprocess.run(["ya", "emit", "quit"], check=False)


def browse(path):
    root = repo_root(path)
    if not root:
        return notify("not in a git repo", "warn")
    rel = os.path.relpath(path, root)
    cmd = ["gh", "browse"] + ([] if rel == "." else [rel])
    branch = run(["git", "-C", root, "branch", "--show-current"])
    if branch and run(["git", "-C", root, "rev-parse", "--abbrev-ref", "@{upstream}"]):
        cmd += ["--branch", branch]
    # direnv: the folder's gh account (GH_TOKEN) and BROWSER, as gh dash gets them in herdr
    if shutil.which("direnv"):
        cmd = ["direnv", "exec", root] + cmd
    r = subprocess.run(cmd, cwd=root, capture_output=True, text=True, env={**os.environ, "DIRENV_LOG_FORMAT": ""})
    if r.returncode != 0:
        notify("gh browse: " + (r.stderr.strip().splitlines() or ["failed"])[-1], "error")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    # no path (an empty folder: nothing hovered): the folder being browsed
    action, paths = sys.argv[1], [p for p in sys.argv[2:] if p] or [os.getcwd()]
    {"relpath": relpath, "to-agent": to_agent, "browse": lambda ps: browse(ps[0])}[action](paths)
