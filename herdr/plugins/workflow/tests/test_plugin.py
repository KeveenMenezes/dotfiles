"""Tests for the keveen.workflow plugin without a running herdr (standard library only).

    cd herdr/plugins/workflow && /opt/homebrew/bin/python3 -I -m unittest discover -s tests -t .
"""
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
import unittest

AQUI = os.path.dirname(os.path.realpath(__file__))
PLUGIN = os.path.dirname(AQUI)
FIX = os.path.join(AQUI, "fixtures")
sys.path.insert(0, PLUGIN)

import hlib  # noqa: E402
import whichkey as wk  # noqa: E402


def carregar(caminho):
    with open(caminho, "rb") as f:
        return tomllib.load(f)


def binds_fixture():
    return {c["key"]: c for c in carregar(os.path.join(FIX, "config.toml"))["keys"]["command"]}


# ── keyboard ──────────────────────────────────────────────────────────────────
class TestParseTeclas(unittest.TestCase):
    def test_letters_and_controls(self):
        self.assertEqual(wk.parse_teclas(b"ab\x7f\r\x01\x15"), (["a", "b", "bs", "enter", "ctrl+a", "ctrl+u"], b""))

    def test_arrows_csi_ss3_and_modifier(self):
        self.assertEqual(wk.parse_teclas(b"\x1b[A\x1bOB\x1b[1;5C\x1b[D")[0], ["up", "down", "right", "left"])

    def test_incomplete_become_rest(self):
        self.assertEqual(wk.parse_teclas(b"\x1b"), ([], b"\x1b"))
        self.assertEqual(wk.parse_teclas(b"x\x1b["), (["x"], b"\x1b["))
        self.assertEqual(wk.parse_teclas("é".encode()[:1]), ([], b"\xc3"))

    def test_utf8_and_alt(self):
        self.assertEqual(wk.parse_teclas("çé".encode())[0], ["ç", "é"])
        self.assertEqual(wk.parse_teclas(b"\x1bx")[0], ["esc", "x"])

    def test_keys_without_meaning_are_unknown_not_question_mark(self):
        # Home, Delete, PgUp, F1: "?" would look like a typed "?" in a prompt or a key in the menu
        self.assertEqual(wk.parse_teclas(b"\x1b[H\x1b[3~\x1b[5~\x1bOP")[0], ["unknown"] * 4)


class TestKeyboard(unittest.TestCase):
    def setUp(self):
        self.r, self.w = os.pipe()
        self.t = wk.Teclado(self.r)

    def tearDown(self):
        for fd in (self.r, self.w):
            try:
                os.close(fd)
            except OSError:
                pass

    def test_sequence_split_across_reads(self):
        os.write(self.w, b"\x1b[")
        threading.Timer(0.01, os.write, (self.w, b"A")).start()
        self.assertEqual(next(self.t), "up")

    def test_unfinished_sequence_is_unknown(self):
        os.write(self.w, b"\x1b[1")
        self.assertEqual(next(self.t), "unknown")

    def test_lone_esc(self):
        os.write(self.w, b"\x1b")
        self.assertEqual(next(self.t), "esc")

    def test_eof_does_not_hang(self):
        os.close(self.w)
        self.assertEqual(next(self.t), "eof")

    def test_type_ahead_and_discard(self):
        os.write(self.w, b"pvs")
        self.assertEqual(next(self.t), "p")
        self.t.descartar()
        os.write(self.w, b"n")
        self.assertEqual(next(self.t), "n")


# ── check ─────────────────────────────────────────────────────────────────────
class TestCheck(unittest.TestCase):
    def erros(self, arvore, binds=None, acoes=None):
        e, _ = wk.check(arvore, binds if binds is not None else binds_fixture(), acoes or {"attention": {}}, base=PLUGIN)
        return e

    def test_real_tree_passes(self):
        config = wk.bindings()
        if not config:
            self.skipTest("herdr config.toml not found")
        erros, _ = wk.check(carregar(os.path.join(PLUGIN, "whichkey.toml")), config, wk.acoes_plugin())
        self.assertEqual(erros, [])

    def test_e2e_fixture_passes(self):
        self.assertEqual(self.erros(carregar(os.path.join(FIX, "tree.toml"))), [])

    def test_placeholder_in_shell_is_rejected(self):
        e = self.erros({"o": {"desc": "x", "a": {"desc": "y", "tool": "task review {input}"}}})
        self.assertTrue(any("becomes shell code" in x for x in e), e)
        e = self.erros({"o": {"desc": "x", "a": {"desc": "y", "sh": "echo {pane}"}}})
        self.assertTrue(any("$WK_PANE" in x for x in e), e)

    def test_shell_braces_without_placeholder_are_accepted(self):
        self.assertEqual(self.erros({"o": {"desc": "x", "a": {"desc": "y", "sh": 'echo "${HOME}" {}'}}}), [])

    def test_structure(self):
        casos = {
            "needs exactly one action": {"a": {"desc": "x", "api": "m", "sh": "true"}},
            "unknown fn": {"a": {"desc": "x", "fn": "nothing"}},
            "unknown pick": {"a": {"desc": "x", "pick": "nothing"}},
            "invalid key": {"ab": {"desc": "x", "fn": "send_prefix"}},
            "reserved key": {"/": {"desc": "x", "fn": "send_prefix"}},
            "unknown placeholder": {"a": {"desc": "x", "api": "m", "params": {"p": "{foo}"}}},
            "invalid placeholder": {"a": {"desc": "x", "confirm": "{pane!r}", "api": "m"}},
            "does not exist in config": {"a": {"bind": "prefix+z"}},
            "only popup/plugin_action": {"a": {"bind": "prefix+y"}},
            "unknown fields": {"a": {"desc": "x", "api": "m", "foo": 1}},
            "leaf without desc": {"a": {"api": "m"}},
            "group without desc": {"g": {"a": {"desc": "x", "api": "m"}}},
            "cannot have subgroups": {"g": {"desc": "g", "sticky": True, "s": {"desc": "s", "a": {"desc": "x", "api": "m"}}}},
            "does not exist in": {"a": {"desc": "x", "script": ["does-not-exist.py"]}},
            "invalid pattern": {"a": {"desc": "x", "api": "m", "prompt": "?", "pattern": "("}},
            "don't fit in the popup": {"g": {"desc": "g", **{c: {"desc": c, "api": "m"} for c in "abcdefghijklmnopq"}}},
            "unknown native action": {"a": {"desc": "x", "native": "switch_tab"}},
        }
        for esperado, arvore in casos.items():
            with self.subTest(esperado):
                self.assertTrue(any(esperado in x for x in self.erros(arvore)), self.erros(arvore))

    def test_bind_to_other_plugin_and_missing_action(self):
        self.assertEqual(self.erros({"a": {"bind": "prefix+x"}}), [])
        e = self.erros({"a": {"bind": "prefix+shift+h"}}, acoes={"outra": {}})
        self.assertTrue(any("does not exist in herdr-plugin.toml" in x for x in e), e)

    def test_description_too_wide_for_the_popup_is_an_error(self):
        e = self.erros({"a": {"desc": "x" * (wk.LARGURA - 5), "api": "m"}})
        self.assertTrue(any("too long" in x for x in e), e)
        self.assertEqual(self.erros({"a": {"desc": "x" * (wk.LARGURA - 6), "api": "m"}}), [])

    def test_duplicate_warning(self):
        _, avisos = wk.check({"a": {"desc": "x", "tool": "/opt/homebrew/bin/lazygit"}}, binds_fixture(), {}, base=PLUGIN)
        self.assertTrue(any("use bind" in a for a in avisos), avisos)


# ── panel drawing ─────────────────────────────────────────────────────────────
ESCAPE = __import__("re").compile(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|[78])")


class TestTela(unittest.TestCase):
    def desenhar(self, *args, cols=40, **kw):
        import contextlib
        import io
        saida = io.StringIO()
        antes = wk.colunas
        wk.colunas = lambda: cols
        try:
            with contextlib.redirect_stdout(saida):
                wk.tela(*args, **kw)
        finally:
            wk.colunas = antes
        return saida.getvalue()

    def linhas_visiveis(self, saida):
        return [ESCAPE.sub("", linha) for linha in saida.split("\r\n")]

    def test_width(self):
        self.assertEqual(hlib.largura(hlib.fg("accent") + "日本a" + hlib.R + "\x1b7"), 5)
        self.assertEqual(hlib.cortar("abc", 3), "abc")
        cortado = hlib.cortar(hlib.fg("accent") + "abcdef" + hlib.R + "\x1b7", 4)
        self.assertEqual(ESCAPE.sub("", cortado), "abc…")
        self.assertTrue(cortado.endswith(hlib.R + "\x1b7"), repr(cortado))  # the reset and the saved cursor stay
        self.assertEqual(hlib.cortar("日本語x", 5), "日本…")

    def test_no_line_wraps_and_nothing_is_cleared(self):
        no = {"a": {"desc": "a description far longer than forty columns can hold", "api": "m"},
              "g": {"desc": "group", "b": {"desc": "b", "api": "m"}}}
        saida = self.desenhar([("g", "a group with a long name too")], no,
                              rodape="a footer that is also much longer than the popup is wide", cols=40)
        self.assertNotIn("\x1b[2J", saida)  # no clear per key: each line erases its own tail
        self.assertTrue(saida.startswith("\x1b[?2026h") and saida.endswith("\x1b[?2026l"), repr(saida[-20:]))
        self.assertIn("\x1b[J", saida)
        for linha in self.linhas_visiveis(saida):
            self.assertLessEqual(hlib.largura(linha), 39, linha)
        self.assertIn("…", saida)

    def test_hints_use_the_readable_dim_color(self):
        antes = wk.bindings
        wk.bindings = lambda: {"prefix+g": {"description": "lazygit", "type": "popup"}}
        try:
            saida = self.desenhar([], {"a": {"bind": "prefix+g"}}, cols=62)
        finally:
            wk.bindings = antes
        self.assertNotIn(hlib.fg("overlay"), saida)
        self.assertIn(hlib.fg("dim"), saida)

    def test_prompt_ignores_unknown_keys_and_keeps_the_end_of_long_input(self):
        telas = []
        antes = wk.tela
        wk.tela = lambda *a, **kw: telas.append(kw["corpo"][-1])
        try:
            texto = wk.ler_texto(iter(["a", "unknown", "b", "enter"]), [], {}, "name?")
            self.assertEqual(texto, "ab")
            wk.ler_texto(iter(["enter"]), [], {}, "name?", "x" * 200 + "END")
        finally:
            wk.tela = antes
        self.assertIn("END", telas[-1])
        self.assertIn("…", telas[-1])


# ── security: placeholders, env and injection ─────────────────────────────────
class TestSecurity(unittest.TestCase):
    def ctx(self, **kw):
        c = wk.Ctx.de_json({"focused_pane_id": "w1:p1", "tab_id": "w1:t1", "workspace_id": "w1",
                            "focused_pane_cwd": tempfile.gettempdir()})
        c.update(kw)
        return c

    def test_malicious_input_does_not_run(self):
        with tempfile.TemporaryDirectory() as d:
            alvo = os.path.join(d, "PWNED")
            saida = os.path.join(d, "args")
            ctx = self.ctx(cwd=d, input=f'a/b 1; touch {alvo}; $(touch {alvo}) `touch {alvo}`')
            folha = {"desc": "x", "sh": f'set -f; printf "%s\\n" $WK_INPUT > {saida}'}
            self.assertIsNone(wk.executar(folha, ctx))
            self.assertFalse(os.path.exists(alvo), "the typed text became a command")
            with open(saida) as f:
                self.assertIn("a/b", f.read().split())

    def test_fmt_only_in_argv_and_empty_becomes_none(self):
        ctx = self.ctx(input="")
        self.assertEqual(wk.fmt({"label": "{input}", "id": "{pane}", "n": 1}, ctx, vazio_none=True),
                         {"label": None, "id": "w1:p1", "n": 1})
        self.assertEqual(wk.fmt(["--branch", "{input}"], self.ctx(input="x; rm -rf ~")), ["--branch", "x; rm -rf ~"])

    def test_env_carries_context(self):
        e = self.ctx(input="héllo").env()
        self.assertEqual((e["WK_PANE"], e["WK_INPUT"], e["WK_DIR"]), ("w1:p1", "héllo", wk.DIR))
        self.assertEqual(json.loads(e["HERDR_PLUGIN_CONTEXT_JSON"])["focused_pane_id"], "w1:p1")

    def test_without_pane_does_not_run(self):
        ctx = self.ctx(pane="")
        self.assertIn("pane is focused", wk.executar({"desc": "x", "api": "pane.close", "params": {"pane_id": "{pane}"}}, ctx))

    def test_clean_strips_escapes(self):
        sujo = "ok\x1b]52;c;ZXZpbA==\x07\x1b[2K\r\tend\x9b"
        limpo = hlib.clean(sujo)
        self.assertNotIn("\x1b", limpo)
        self.assertNotIn("\t", limpo)
        self.assertNotIn("\x9b", limpo)
        self.assertTrue(limpo.startswith("ok") and limpo.endswith("end "))

    def test_sh_error_goes_to_the_footer_without_colors(self):
        self.assertEqual(wk.executar({"desc": "x", "sh": r"printf 'a\n\033[31mno\033[0m task\n' >&2; exit 1"}, self.ctx()),
                         "no task")
        self.assertEqual(wk.executar({"desc": "x", "sh": "sleep 5", "timeout": 0.1}, self.ctx()), "did not finish in 0.1s")

    def test_empty_error_becomes_exception_name(self):
        def boom(ctx, arg):
            raise StopIteration
        wk.FN["_boom"] = boom
        try:
            self.assertEqual(wk.executar({"desc": "x", "fn": "_boom"}, self.ctx()), "StopIteration")
        finally:
            del wk.FN["_boom"]


# ── bind ──────────────────────────────────────────────────────────────────────
class TestBind(unittest.TestCase):
    def setUp(self):
        self.specs = []
        self._orig = hlib.apos_sair
        hlib.apos_sair = lambda spec, env=None: self.specs.append((spec, env))
        self._cfg = wk.CONFIG
        wk.CONFIG = os.path.join(FIX, "config.toml")
        wk._cache.clear()
        self.ctx = wk.Ctx.de_json({"focused_pane_id": "w1:p1", "tab_id": "w1:t1", "workspace_id": "w1",
                                   "focused_pane_cwd": "/tmp"})

    def tearDown(self):
        hlib.apos_sair = self._orig
        wk.CONFIG = self._cfg
        wk._cache.clear()

    def test_popup_becomes_tool_with_config_command(self):
        self.assertIsNone(wk.executar({"bind": "prefix+ctrl+g"}, self.ctx))
        spec, _ = self.specs[0]
        self.assertEqual(spec["api"], "plugin.pane.open")
        self.assertEqual(spec["params"]["entrypoint"], "tool")
        self.assertEqual(spec["params"]["env"]["TOOL_CMD"], "/opt/homebrew/bin/lazygit")
        self.assertEqual(spec["params"]["env"]["WK_PANE"], "w1:p1")

    def test_own_plugin_action_runs_manifest_command(self):
        self.assertIsNone(wk.executar({"bind": "prefix+shift+h"}, self.ctx))
        spec, env = self.specs[0]
        self.assertEqual(spec["argv"], ["bash", "attention.sh"])
        self.assertEqual(json.loads(env["HERDR_PLUGIN_CONTEXT_JSON"])["focused_pane_id"], "w1:p1")

    def test_other_plugin_action_uses_invoke_with_context(self):
        wk.executar({"bind": "prefix+x"}, self.ctx)
        spec, _ = self.specs[0]
        self.assertEqual(spec["api"], "plugin.action.invoke")
        self.assertEqual(spec["params"]["context"]["focused_pane_id"], "w1:p1")

    def test_readable_shortcut(self):
        self.assertEqual(wk.atalho_legivel("prefix+ctrl+g"), "^b ^g")
        self.assertEqual(wk.atalho_legivel("prefix+shift+h"), "^b H")


# ── hlib.api against a fake socket ────────────────────────────────────────────
class ServidorFalso:
    def __init__(self, responder):
        self.dir = tempfile.mkdtemp()
        self.caminho = os.path.join(self.dir, "s.sock")
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.bind(self.caminho)
        self.sock.listen(5)
        self.responder = responder
        threading.Thread(target=self._loop, daemon=True).start()

    def _loop(self):
        while True:
            try:
                c, _ = self.sock.accept()
            except OSError:
                return
            req = json.loads(c.makefile().readline())
            resp = self.responder(req)
            if resp is not None:
                c.sendall((json.dumps(resp) + "\n").encode())
                c.close()
            else:
                time.sleep(0.5)  # does not answer (timeout)
                c.close()

    def fechar(self):
        self.sock.close()


class TestApi(unittest.TestCase):
    def usar(self, responder):
        srv = ServidorFalso(responder)
        self.addCleanup(srv.fechar)
        orig = hlib.SOCK
        hlib.SOCK = srv.caminho
        self.addCleanup(setattr, hlib, "SOCK", orig)

    def test_ok_and_error_with_code(self):
        self.usar(lambda r: {"id": r["id"], "result": {"x": 1}} if r["method"] == "a"
                  else {"id": r["id"], "error": {"code": "ui_busy", "message": "busy"}})
        self.assertEqual(hlib.api("a"), {"x": 1})
        with self.assertRaises(hlib.HerdrError) as cm:
            hlib.api("b")
        self.assertEqual(cm.exception.code, "ui_busy")

    def test_mismatched_response(self):
        self.usar(lambda r: {"id": "other", "result": {}})
        with self.assertRaises(hlib.HerdrError):
            hlib.api("a")

    def test_timeout(self):
        self.usar(lambda r: None)
        t = time.monotonic()
        with self.assertRaises(hlib.HerdrError) as cm:
            hlib.api("a", timeout=0.1)
        self.assertEqual(cm.exception.code, "socket")
        self.assertLess(time.monotonic() - t, 0.4)


class TestAfterExit(unittest.TestCase):
    def setUp(self):
        self.chamadas, self.avisos = [], []
        self._api, self._notif = hlib.api, hlib.notificar
        hlib.notificar = lambda t, c="": self.avisos.append((t, c))
        p = subprocess.Popen(["true"])
        p.wait()
        self.morto = p.pid

    def tearDown(self):
        hlib.api, hlib.notificar = self._api, self._notif

    def test_retries_only_on_ui_busy(self):
        def api(m, p=None):
            self.chamadas.append(m)
            if len(self.chamadas) < 3:
                raise hlib.HerdrError("ui_busy", "busy")
            return {}
        hlib.api = api
        hlib._rodar_apos_sair(self.morto, {"api": "plugin.pane.open", "params": {}})
        self.assertEqual(len(self.chamadas), 3)
        self.assertEqual(self.avisos, [])

    def test_other_error_notifies_once(self):
        def api(m, p=None):
            self.chamadas.append(m)
            raise hlib.HerdrError("plugin_not_found", "no plugin")
        hlib.api = api
        hlib._rodar_apos_sair(self.morto, {"api": "plugin.pane.open", "params": {}})
        self.assertEqual(len(self.chamadas), 1)
        self.assertEqual(len(self.avisos), 1)

    def test_command_failing_without_ui_busy_does_not_retry(self):
        with tempfile.TemporaryDirectory() as d:
            conta = os.path.join(d, "n")
            hlib._rodar_apos_sair(self.morto, {"argv": ["/bin/bash", "-c", f"echo x >> {conta}; exit 3"]})
            with open(conta) as f:
                self.assertEqual(len(f.read().split()), 1)
        self.assertEqual(len(self.avisos), 1)


# ── actions that change focus run after the menu closes ───────────────────────
class TestFocusAfter(unittest.TestCase):
    def setUp(self):
        self.specs = []
        self._apos, self._api = hlib.apos_sair, wk.api
        hlib.apos_sair = lambda spec, env=None: self.specs.append(spec)
        self.ctx = wk.Ctx.de_json({"focused_pane_id": "w1:p1", "tab_id": "w1:t1", "workspace_id": "w1",
                                   "focused_pane_cwd": "/tmp"})

    def tearDown(self):
        hlib.apos_sair, wk.api = self._apos, self._api

    def test_changing_focus_closes_the_menu_first(self):
        for folha in ({"desc": "x", "api": "tab.focus", "params": {"tab_id": "w1:t2"}},
                      {"desc": "x", "api": "workspace.create", "params": {"label": "n", "focus": True}},
                      {"desc": "x", "api": "pane.split", "params": {"target_pane_id": "{pane}"}, "after": True},
                      {"desc": "x", "herdr": ["worktree", "create", "--focus"], "after": True}):
            with self.subTest(folha):
                self.specs.clear()
                wk.api = lambda *a, **k: self.fail("ran with the menu open")
                self.assertIs(wk.executar(folha, self.ctx), wk.FECHAR)
                self.assertEqual(len(self.specs), 1)

    def test_native_action_runs_in_client_after_menu(self):
        wk.api = lambda *a, **k: self.fail("ran with the menu open")
        self.assertIs(wk.executar({"desc": "x", "native": "copy_mode"}, self.ctx), wk.FECHAR)
        self.assertEqual(self.specs, [{"api": "client.action.invoke", "params": {"action": "copy_mode"}}])

    def test_without_focus_change_runs_right_away(self):
        chamadas = []
        wk.api = lambda m, p=None: chamadas.append(m) or {}
        self.assertIsNone(wk.executar({"desc": "x", "api": "pane.zoom", "params": {"pane_id": "{pane}"}}, self.ctx))
        self.assertEqual(chamadas, ["pane.zoom"])
        self.assertEqual(self.specs, [])

    def test_workspace_step_focuses_and_reopens_menu_at_target(self):
        def api(m, p=None):
            if m == "workspace.list":
                return {"workspaces": [{"workspace_id": "w1", "number": 1, "active_tab_id": "w1:t1", "label": "one"},
                                       {"workspace_id": "w2", "number": 2, "active_tab_id": "w2:t9", "label": "two"}]}
            if m == "layout.export":
                return {"layout": {"focused_pane_id": "w2:p7"}}
            self.fail(f"unexpected api {m}")
        wk.api = api
        self.assertIs(wk.executar({"desc": "x", "fn": "workspace_step", "arg": 1}, self.ctx), wk.FECHAR)
        foco, reabre = self.specs[0]["seq"]
        self.assertEqual(foco, {"api": "workspace.focus", "params": {"workspace_id": "w2"}})
        self.assertEqual(reabre["params"]["entrypoint"], "whichkey")
        self.assertEqual(reabre["params"]["env"]["WK_START"], "w")
        self.assertEqual(json.loads(reabre["params"]["env"]["WK_CTX"])["focused_pane_id"], "w2:p7")


# ── worktree pickers: nothing to pick is a footer message, not a popup ────────
class TestWorktrees(unittest.TestCase):
    def setUp(self):
        self.specs, self.wts = [], []
        self._apos, self._cli = hlib.apos_sair, hlib.cli
        hlib.apos_sair = lambda spec, env=None: self.specs.append(spec)
        hlib.cli = lambda *a, **k: {"worktrees": self.wts}
        self.ctx = wk.Ctx.de_json({"focused_pane_id": "w1:p1", "tab_id": "w1:t1", "workspace_id": "w1"})

    def tearDown(self):
        hlib.apos_sair, hlib.cli = self._apos, self._cli

    def pick(self, tipo):
        self.specs.clear()
        return wk.executar({"desc": "x", "pick": tipo}, self.ctx)

    def test_none_is_said_in_the_footer(self):
        for tipo in wk.WORKTREE:
            self.assertEqual(self.pick(tipo), "no worktrees in this workspace")
            self.assertEqual(self.specs, [])

    def test_remove_needs_a_linked_one_open_as_a_workspace(self):
        self.wts = [{"path": "/main", "is_linked_worktree": False, "open_workspace_id": "w1"},
                    {"path": "/a", "is_linked_worktree": True}]
        self.assertIn("nothing to remove", self.pick("worktree-remove"))
        self.assertEqual(self.specs, [])
        self.assertIsNone(self.pick("worktree-open"))
        self.assertEqual(len(self.specs), 1)
        self.wts.append({"path": "/b", "is_linked_worktree": True, "open_workspace_id": "w2"})
        self.assertIsNone(self.pick("worktree-remove"))
        self.assertEqual([w["path"] for w in wk.worktrees(self.ctx, "worktree-remove")], ["/b"])


# ── docs ──────────────────────────────────────────────────────────────────────
class TestDoc(unittest.TestCase):
    def test_readme_up_to_date(self):
        if not os.path.exists(wk.README):
            self.skipTest("dotfiles README not found")
        with open(wk.README, encoding="utf-8") as f:
            atual = f.read()
        tabela = wk.doc(carregar(os.path.join(PLUGIN, "whichkey.toml")))
        self.assertEqual(wk.doc_no_readme(atual, tabela), atual, "run: whichkey.py doc --write")

    def test_required_markers_and_escaped_pipe(self):
        with self.assertRaises(ValueError):
            wk.doc_no_readme("no markers", "x")
        self.assertIn("a \\| b", wk.doc({"a": {"desc": "a | b", "api": "m"}}))


if __name__ == "__main__":
    unittest.main()
