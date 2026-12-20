#!/opt/homebrew/bin/python3 -I
"""Tests for bin/rider-bridge against a fake herdr socket (a thread answering from a table and logging every
request) and fake nvim/osascript/open/herdr/launcher in PATH that log their calls. The real herdr, nvim and Rider
are never touched.
    python3 bin/tests/rider-bridge.test.py
"""
import json
import os
import shutil
import socket
import subprocess
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
BRIDGE = os.environ.get("RIDER_BRIDGE_UNDER_TEST") or os.path.join(HERE, "..", "rider-bridge")


class FakeHerdr:
    def __init__(self, path, panes, procs):
        self.path, self.panes, self.procs, self.calls = path, panes, procs, []
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.bind(path)
        self.sock.listen(16)
        threading.Thread(target=self.serve, daemon=True).start()

    def answer(self, method, params):
        if method == "pane.list":
            return {"panes": self.panes}
        if method == "pane.process_info":
            return {"process_info": {"foreground_processes": self.procs.get(params["pane_id"], [])}}
        if method == "tab.create":
            return {"root_pane": {"pane_id": "wN:pT"}}
        if method == "workspace.create":
            return {"root_pane": {"pane_id": "wW:p1"}}
        return {}

    def serve(self):
        while True:
            try:
                conn, _ = self.sock.accept()
            except OSError:
                return
            with conn:
                buf = b""
                while not buf.endswith(b"\n"):
                    chunk = conn.recv(65536)
                    if not chunk:
                        break
                    buf += chunk
                req = json.loads(buf)
                self.calls.append((req["method"], req.get("params") or {}))
                resp = {"id": req["id"], "result": self.answer(req["method"], req.get("params") or {})}
                conn.sendall((json.dumps(resp) + "\n").encode())

    def methods(self):
        return [m for m, _ in self.calls if m not in ("pane.list", "pane.process_info")]

    def close(self):
        self.sock.close()


class Bridge(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="rb-", dir="/tmp")  # short: AF_UNIX paths are limited to ~104 bytes
        self.log = os.path.join(self.tmp, "calls.log")
        self.fake = os.path.join(self.tmp, "fakebin")
        self.rundir = os.path.join(self.tmp, "run")
        os.makedirs(self.fake)
        os.makedirs(os.path.join(self.rundir, "x1"))
        # every fake logs "<name> <args>"; nvim fails when NVIM_RC says so
        for name in ("nvim", "osascript", "open", "herdr", "rider", "pgrep", "lsof"):
            body = f'#!/bin/bash\necho "{name} $*" >>"{self.log}"\n'
            if name == "nvim":
                body += '[ -n "$NVIM_SLEEP" ] && sleep "$NVIM_SLEEP"\n'
            if name == "osascript":
                # the script is compiled for real (osacompile, nothing runs): a syntax error fails like osascript does
                body += (f'/usr/bin/osacompile -o "{self.tmp}/c.scpt" -e "$2" 2>>"{self.log}" || '
                         '{ echo "osascript: syntax error" >>"' + self.log + '"; exit 1; }\n'
                         'echo "${CHOICE:-}"\n')
            if name == "nvim":
                body += 'exit ${NVIM_RC:-0}\n'
            p = os.path.join(self.fake, name)
            with open(p, "w") as f:
                f.write(body)
            os.chmod(p, 0o755)
        # a project: task/repo/App.sln, task/repo/src/Foo.cs (git repo), and a folder with no .sln
        self.task = os.path.join(self.tmp, "task")
        self.repo = os.path.join(self.task, "repo")
        os.makedirs(os.path.join(self.repo, "src"))
        open(os.path.join(self.repo, "App.sln"), "w").close()
        self.cs = os.path.join(self.repo, "src", "Foo.cs")
        open(self.cs, "w").close()
        subprocess.run(["git", "init", "-q", self.repo], check=True)
        self.empty = os.path.join(self.tmp, "empty")
        os.makedirs(self.empty)
        self.herdr = None

    def tearDown(self):
        if self.herdr:
            self.herdr.close()
        shutil.rmtree(self.tmp, ignore_errors=True)

    def serve(self, panes, procs=None):
        self.herdr = FakeHerdr(os.path.join(self.tmp, "h.sock"), panes, procs or {})

    def nvim_server(self, pid):
        open(os.path.join(self.rundir, "x1", f"nvim.{pid}.0"), "w").close()

    def run_bridge(self, *args, **env):
        e = dict(os.environ, PATH=f"{self.fake}:/usr/bin:/bin", HERDR_SOCKET_PATH=os.path.join(self.tmp, "h.sock"),
                 RIDER_LAUNCHER=os.path.join(self.fake, "rider"), RIDER_BRIDGE_NVIM_RUNDIR=self.rundir, **env)
        r = subprocess.run([BRIDGE, *args], env=e, capture_output=True, text=True, timeout=20)
        self.rc, self.err = r.returncode, r.stderr
        # the launcher runs detached: wait for its line
        for _ in range(50):
            if not args or args[0] != "here" or self.rc != 0 or "rider " in self.calls() or "nvim " in self.calls():
                break
            subprocess.run(["sleep", "0.05"])
        return self.rc

    def calls(self):
        try:
            with open(self.log) as f:
                return f.read()
        except FileNotFoundError:
            return ""

    # --- here ---

    def test_here_nvim_pane_runs_rider_open_in_that_nvim(self):
        self.serve([{"pane_id": "w1:p1", "workspace_id": "w1", "focused": True, "cwd": self.repo}],
                   {"w1:p1": [{"pid": 4242, "name": "nvim", "cwd": self.repo}]})
        self.nvim_server(4242)
        self.assertEqual(self.run_bridge("here"), 0, self.err)
        sock = os.path.join(self.rundir, "x1", "nvim.4242.0")
        self.assertIn(f"nvim --server {sock} --remote-expr v:lua.require'config.rider'.open()", self.calls())
        self.assertNotIn("rider ", self.calls())

    def test_here_nvim_server_is_the_child_process(self):
        self.serve([{"pane_id": "w1:p1", "workspace_id": "w1", "focused": True}],
                   {"w1:p1": [{"pid": 100, "name": "nvim", "cwd": self.repo}]})
        self.nvim_server(101)
        with open(os.path.join(self.fake, "pgrep"), "a") as f:
            f.write('[[ "$*" == "-P 100" ]] && echo 101\n')
        self.assertEqual(self.run_bridge("here"), 0, self.err)
        self.assertIn("nvim.101.0 --remote-expr", self.calls())

    def restarted_nvim(self, tui=100, server=555, decoy=777):
        """After :restart: the server is a new nvim --embed (ppid 1), not the TUI's child; the TUI reaches it
        through a unix socket. A decoy server is connected to someone else."""
        self.nvim_server(server)
        self.nvim_server(decoy)
        with open(os.path.join(self.fake, "lsof"), "a") as f:
            f.write(f'[[ "$*" == *"-p {tui}" ]] && printf "p{tui}\\nf11\\nd0x8dfa\\nn->0xD766\\n"\n'
                    f'[[ "$*" == *"-p {server},{decoy}" ]] && printf "p{server}\\nf9\\nd0xd766\\nn{self.rundir}/x1/nvim.{server}.0\\n'
                    f'p{decoy}\\nf9\\nd0x1234\\nn->0x9999\\n"\n'
                    'exit 0\n')
        return os.path.join(self.rundir, "x1", f"nvim.{server}.0")

    def test_here_nvim_server_after_restart_found_by_its_unix_peer(self):
        self.serve([{"pane_id": "w1:p1", "workspace_id": "w1", "focused": True}],
                   {"w1:p1": [{"pid": 100, "name": "nvim", "cwd": self.repo}]})
        sock = self.restarted_nvim()
        self.assertEqual(self.run_bridge("here"), 0, self.err)
        self.assertIn(f"nvim --server {sock} --remote-expr v:lua.require'config.rider'.open()", self.calls())
        self.assertNotIn("nvim.777.0", self.calls())

    def test_here_shell_pane_opens_the_sln_above(self):
        self.serve([{"pane_id": "w1:p2", "workspace_id": "w1", "focused": True, "foreground_cwd": os.path.join(self.repo, "src")}])
        self.assertEqual(self.run_bridge("here"), 0, self.err)
        self.assertIn(f"rider {os.path.join(self.repo, 'App.sln')}\n", self.calls())

    def test_here_nvim_without_socket_falls_back_to_its_folder(self):
        self.serve([{"pane_id": "w1:p1", "workspace_id": "w1", "focused": True}],
                   {"w1:p1": [{"pid": 7, "name": "nvim", "cwd": self.repo}]})
        self.assertEqual(self.run_bridge("here"), 0, self.err)
        self.assertIn(f"rider {os.path.join(self.repo, 'App.sln')}", self.calls())

    def test_here_task_folder_finds_the_sln_below(self):
        self.serve([{"pane_id": "w1:p1", "workspace_id": "w1", "focused": True, "foreground_cwd": self.task}])
        self.assertEqual(self.run_bridge("here"), 0, self.err)
        self.assertIn(f"rider {os.path.join(self.repo, 'App.sln')}", self.calls())

    def test_here_several_sln_asks_and_opens_the_choice(self):
        # a folder with an accent and the " — " separator: the list must still compile as AppleScript
        acc = os.path.join(self.task, "repo-ação")
        os.makedirs(acc)
        open(os.path.join(acc, "Other.sln"), "w").close()
        self.serve([{"pane_id": "w1:p1", "workspace_id": "w1", "focused": True, "foreground_cwd": self.task}])
        choice = f"Other.sln — {acc}"
        self.assertEqual(self.run_bridge("here", CHOICE=choice), 0, self.err)
        self.assertIn("choose from list", self.calls())
        self.assertIn(choice, self.calls())
        self.assertNotIn("syntax error", self.calls())
        self.assertIn(f"rider {os.path.join(acc, 'Other.sln')}", self.calls())

    def test_here_several_sln_cancelled_opens_nothing(self):
        open(os.path.join(self.repo, "Other.sln"), "w").close()
        self.serve([{"pane_id": "w1:p1", "workspace_id": "w1", "focused": True, "foreground_cwd": self.repo}])
        self.assertEqual(self.run_bridge("here", CHOICE="false"), 0, self.err)
        self.assertNotIn("rider ", self.calls())

    def test_here_no_sln_notifies_and_opens_nothing(self):
        self.serve([{"pane_id": "w1:p1", "workspace_id": "w1", "focused": True, "foreground_cwd": self.empty}])
        self.assertEqual(self.run_bridge("here"), 1)
        self.assertIn("display notification", self.calls())
        self.assertIn("no .sln", self.err)
        self.assertNotIn("rider ", self.calls())

    def test_notification_with_accents_compiles(self):
        acc = os.path.join(self.tmp, "sem-solução")
        os.makedirs(acc)
        self.serve([{"pane_id": "w1:p1", "workspace_id": "w1", "focused": True, "foreground_cwd": acc}])
        self.assertEqual(self.run_bridge("here"), 1)
        self.assertIn("display notification", self.calls())
        self.assertNotIn("syntax error", self.calls())

    def test_nvim_busy_times_out_and_opens_a_new_tab(self):
        self.serve([{"pane_id": "w1:p1", "workspace_id": "w1", "focused": False, "foreground_cwd": self.repo}],
                   {"w1:p1": [{"pid": 101, "name": "nvim", "argv0": "nvim"}]})
        self.nvim_server(101)
        self.assertEqual(self.run_bridge("nvim", self.cs, "3", "1", NVIM_SLEEP="2", RIDER_BRIDGE_NVIM_TIMEOUT="0.5"), 0,
                         self.err)
        self.assertNotIn("Traceback", self.err)
        self.assertIn("pane run", self.calls())

    def test_here_without_herdr_notifies(self):
        self.assertEqual(self.run_bridge("here"), 1)
        self.assertIn("herdr is not answering", self.err)
        self.assertIn("display notification", self.calls())

    # --- nvim ---

    def test_nvim_reuses_the_worktree_nvim_and_focuses_its_pane(self):
        self.serve([
            {"pane_id": "w9:p1", "workspace_id": "w9", "focused": True, "foreground_cwd": self.empty},
            {"pane_id": "w1:p3", "workspace_id": "w1", "focused": False, "foreground_cwd": self.repo},
        ], {"w9:p1": [{"pid": 50, "name": "nvim", "cwd": self.empty}],
            "w1:p3": [{"pid": 60, "name": "nvim", "cwd": self.repo}]})
        self.nvim_server(50)
        self.nvim_server(60)
        self.assertEqual(self.run_bridge("nvim", self.cs, "12", "5"), 0, self.err)
        self.assertIn("nvim.60.0 --remote-expr execute(['edit ' . fnameescape('", self.calls())
        self.assertIn("'call cursor(12, 5)'", self.calls())
        self.assertNotIn("nvim.50.0", self.calls())
        self.assertEqual(self.herdr.methods(), ["pane.focus"])
        self.assertIn(("pane.focus", {"pane_id": "w1:p3"}), self.herdr.calls)
        self.assertIn("open -a Ghostty", self.calls())

    def test_nvim_restarted_nvim_is_reused_not_a_new_tab(self):
        self.serve([{"pane_id": "w1:p3", "workspace_id": "w1", "cwd": self.repo}],
                   {"w1:p3": [{"pid": 100, "name": "nvim", "cwd": self.repo}]})
        sock = self.restarted_nvim()
        self.assertEqual(self.run_bridge("nvim", self.cs, "10"), 0, self.err)
        self.assertIn(f"nvim --server {sock} --remote-expr", self.calls())
        self.assertNotIn("tab.create", [m for m, _ in self.herdr.calls])
        self.assertIn(("pane.focus", {"pane_id": "w1:p3"}), self.herdr.calls)
        self.assertNotIn("pane run", self.calls())

    def test_nvim_in_the_task_folder_counts(self):
        self.serve([{"pane_id": "w1:p3", "workspace_id": "w1", "focused": False, "foreground_cwd": self.task}],
                   {"w1:p3": [{"pid": 61, "name": "nvim", "cwd": self.task}]})
        self.nvim_server(61)
        self.assertEqual(self.run_bridge("nvim", self.cs, "3"), 0, self.err)
        self.assertIn("nvim.61.0 --remote-expr", self.calls())

    def test_nvim_none_open_new_tab_in_the_worktree_workspace(self):
        self.serve([
            {"pane_id": "w9:p1", "workspace_id": "w9", "focused": True, "foreground_cwd": self.empty},
            {"pane_id": "w1:p1", "workspace_id": "w1", "focused": False, "foreground_cwd": self.task},
        ])
        self.assertEqual(self.run_bridge("nvim", self.cs, "7"), 0, self.err)
        create = [p for m, p in self.herdr.calls if m == "tab.create"]
        self.assertEqual(len(create), 1)
        self.assertEqual(create[0]["workspace_id"], "w1")
        self.assertEqual(os.path.realpath(create[0]["cwd"]), os.path.realpath(self.repo))
        self.assertIn("herdr pane run wN:pT nvim +7 '", self.calls())
        self.assertIn("Foo.cs'", self.calls())

    def test_nvim_no_workspace_creates_one(self):
        self.serve([{"pane_id": "w9:p1", "workspace_id": "w9", "focused": True, "foreground_cwd": self.empty}])
        self.assertEqual(self.run_bridge("nvim", self.cs, "1"), 0, self.err)
        self.assertIn("workspace.create", self.herdr.methods())
        self.assertIn("herdr pane run wW:p1 nvim +1", self.calls())

    def test_nvim_remote_fails_opens_a_new_tab(self):
        self.serve([{"pane_id": "w1:p3", "workspace_id": "w1", "focused": False, "foreground_cwd": self.repo}],
                   {"w1:p3": [{"pid": 60, "name": "nvim", "cwd": self.repo}]})
        self.nvim_server(60)
        self.assertEqual(self.run_bridge("nvim", self.cs, "2", NVIM_RC="1"), 0, self.err)
        self.assertIn("tab.create", self.herdr.methods())

    def test_usage(self):
        self.assertEqual(self.run_bridge(), 2)

    # --- nvim --reuse (yazi's Enter, through nvim-tab.sh) ---

    def test_reuse_opens_in_the_worktree_nvim_without_cursor_or_ghostty(self):
        self.serve([
            {"pane_id": "w9:p1", "workspace_id": "w9", "focused": True, "foreground_cwd": self.empty},
            {"pane_id": "w1:p3", "workspace_id": "w1", "focused": False, "foreground_cwd": self.repo},
        ], {"w9:p1": [{"pid": 50, "name": "nvim", "cwd": self.empty}],
            "w1:p3": [{"pid": 60, "name": "nvim", "cwd": self.repo}]})
        self.nvim_server(50)
        self.nvim_server(60)
        self.assertEqual(self.run_bridge("nvim", "--reuse", self.cs), 0, self.err)
        self.assertIn("nvim.60.0 --remote-expr execute(['edit ' . fnameescape('", self.calls())
        self.assertNotIn("cursor(", self.calls())
        self.assertNotIn("nvim.50.0", self.calls())
        self.assertEqual(self.herdr.methods(), ["pane.focus"])
        self.assertIn(("pane.focus", {"pane_id": "w1:p3"}), self.herdr.calls)
        self.assertNotIn("open -a Ghostty", self.calls())

    def test_reuse_several_files_edit_the_first_badd_the_rest(self):
        other = os.path.join(self.repo, "src", "Bar.cs")
        open(other, "w").close()
        self.serve([{"pane_id": "w1:p3", "workspace_id": "w1", "foreground_cwd": self.repo}],
                   {"w1:p3": [{"pid": 60, "name": "nvim", "cwd": self.repo}]})
        self.nvim_server(60)
        self.assertEqual(self.run_bridge("nvim", "--reuse", self.cs, other), 0, self.err)
        self.assertIn("Foo.cs'), 'badd ' . fnameescape('", self.calls())
        self.assertIn("Bar.cs')])", self.calls())

    def test_reuse_no_nvim_in_the_worktree_exits_3_quietly(self):
        self.serve([{"pane_id": "w9:p1", "workspace_id": "w9", "focused": True, "foreground_cwd": self.empty},
                    {"pane_id": "w1:p1", "workspace_id": "w1", "foreground_cwd": self.repo}],
                   {"w9:p1": [{"pid": 50, "name": "nvim", "cwd": self.empty}]})
        self.nvim_server(50)
        self.assertEqual(self.run_bridge("nvim", "--reuse", self.cs), 3, self.err)
        self.assertEqual(self.herdr.methods(), [])
        self.assertNotIn("--remote-expr", self.calls())
        self.assertNotIn("display notification", self.calls())
        self.assertNotIn("pane run", self.calls())

    def test_reuse_nvim_refuses_exits_3(self):
        self.serve([{"pane_id": "w1:p3", "workspace_id": "w1", "foreground_cwd": self.repo}],
                   {"w1:p3": [{"pid": 60, "name": "nvim", "cwd": self.repo}]})
        self.nvim_server(60)
        self.assertEqual(self.run_bridge("nvim", "--reuse", self.cs, NVIM_RC="1"), 3, self.err)
        self.assertEqual(self.herdr.methods(), [])

    def test_reuse_without_herdr_exits_3_without_notification(self):
        self.assertEqual(self.run_bridge("nvim", "--reuse", self.cs), 3)
        self.assertNotIn("display notification", self.calls())


NVIM_TAB = os.path.join(HERE, "..", "..", "herdr", "plugins", "workflow", "nvim-tab.sh")


class NvimTab(unittest.TestCase):
    """nvim-tab.sh with a fake rider-bridge (exits $REUSE_RC) and a fake herdr that logs and answers tab create."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="nt-", dir="/tmp")
        self.log = os.path.join(self.tmp, "calls.log")
        self.fake = os.path.join(self.tmp, "fakebin")
        os.makedirs(self.fake)
        bodies = {
            "rider-bridge": 'echo "rider-bridge $*" >>"{log}"\nexit ${{REUSE_RC:-0}}\n',
            "herdr": 'echo "herdr $*" >>"{log}"\n[ "$1 $2" = "tab create" ] && '
                     'echo \'{{"result":{{"root_pane":{{"pane_id":"w1:pN"}}}}}}\'\nexit 0\n',
        }
        for name, body in bodies.items():
            path = os.path.join(self.fake, name)
            with open(path, "w") as f:
                f.write("#!/bin/sh\n" + body.format(log=self.log))
            os.chmod(path, 0o755)
        self.dir = os.path.join(self.tmp, "proj")
        os.makedirs(self.dir)
        self.file = os.path.join(self.dir, "a.txt")
        open(self.file, "w").close()

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_tab(self, *args, **env):
        # nvim-tab.sh puts Homebrew first in PATH: the fakes go by HERDR_BIN and RIDER_BRIDGE, never the real herdr
        e = dict(os.environ, HOME=self.tmp, PATH="/usr/bin:/bin", HERDR_ENV="1",
                 HERDR_BIN=os.path.join(self.fake, "herdr"), RIDER_BRIDGE=os.path.join(self.fake, "rider-bridge"))
        e.update(env)
        r = subprocess.run(["/bin/sh", NVIM_TAB, *args], env=e, capture_output=True, text=True, timeout=20,
                           cwd=self.dir)
        try:
            with open(self.log) as f:
                self.calls = f.read()
        except FileNotFoundError:
            self.calls = ""
        return r.returncode

    def test_file_reused_creates_no_tab(self):
        self.assertEqual(self.run_tab(self.file, REUSE_RC="0"), 0)
        self.assertIn(f"rider-bridge nvim --reuse {self.file}", self.calls)
        self.assertNotIn("herdr tab create", self.calls)

    def test_file_not_reused_opens_a_tab_named_after_the_folder(self):
        self.assertEqual(self.run_tab(self.file, REUSE_RC="3"), 0)
        self.assertIn("rider-bridge nvim --reuse", self.calls)
        self.assertIn("--label proj --focus", self.calls)
        self.assertIn(f"herdr pane run w1:pN nvim '{self.file}'", self.calls)

    def test_folder_skips_reuse(self):
        self.run_tab(self.dir)
        self.assertNotIn("rider-bridge", self.calls)
        self.assertIn("herdr pane run w1:pN nvim .", self.calls)

    def test_run_skips_reuse(self):
        self.run_tab("--run", "claude", self.dir)
        self.assertNotIn("rider-bridge", self.calls)
        self.assertIn("herdr pane run w1:pN claude", self.calls)

    def test_outside_herdr_skips_reuse(self):
        self.run_tab(self.file, HERDR_ENV="0")
        self.assertNotIn("rider-bridge", self.calls)


if __name__ == "__main__":
    unittest.main(verbosity=2)
