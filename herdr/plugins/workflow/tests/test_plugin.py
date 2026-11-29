"""Testes do plugin keveen.workflow sem herdr rodando (só biblioteca padrão).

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


# ── teclado ───────────────────────────────────────────────────────────────────
class TestParseTeclas(unittest.TestCase):
    def test_letras_e_controles(self):
        self.assertEqual(wk.parse_teclas(b"ab\x7f\r\x01\x15"), (["a", "b", "bs", "enter", "ctrl+a", "ctrl+u"], b""))

    def test_setas_csi_ss3_e_modificador(self):
        self.assertEqual(wk.parse_teclas(b"\x1b[A\x1bOB\x1b[1;5C\x1b[D")[0], ["up", "down", "right", "left"])

    def test_incompletos_viram_resto(self):
        self.assertEqual(wk.parse_teclas(b"\x1b"), ([], b"\x1b"))
        self.assertEqual(wk.parse_teclas(b"x\x1b["), (["x"], b"\x1b["))
        self.assertEqual(wk.parse_teclas("é".encode()[:1]), ([], b"\xc3"))

    def test_utf8_e_alt(self):
        self.assertEqual(wk.parse_teclas("çé".encode())[0], ["ç", "é"])
        self.assertEqual(wk.parse_teclas(b"\x1bx")[0], ["esc", "x"])


class TestTeclado(unittest.TestCase):
    def setUp(self):
        self.r, self.w = os.pipe()
        self.t = wk.Teclado(self.r)

    def tearDown(self):
        for fd in (self.r, self.w):
            try:
                os.close(fd)
            except OSError:
                pass

    def test_sequencia_partida_entre_reads(self):
        os.write(self.w, b"\x1b[")
        threading.Timer(0.01, os.write, (self.w, b"A")).start()
        self.assertEqual(next(self.t), "up")

    def test_esc_sozinho(self):
        os.write(self.w, b"\x1b")
        self.assertEqual(next(self.t), "esc")

    def test_eof_nao_trava(self):
        os.close(self.w)
        self.assertEqual(next(self.t), "eof")

    def test_digitacao_adiantada_e_descartar(self):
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

    def test_arvore_real_passa(self):
        config = wk.bindings()
        if not config:
            self.skipTest("config.toml do herdr não encontrado")
        erros, _ = wk.check(carregar(os.path.join(PLUGIN, "whichkey.toml")), config, wk.acoes_plugin())
        self.assertEqual(erros, [])

    def test_fixture_e2e_passa(self):
        self.assertEqual(self.erros(carregar(os.path.join(FIX, "tree.toml"))), [])

    def test_placeholder_em_shell_e_rejeitado(self):
        e = self.erros({"o": {"desc": "x", "a": {"desc": "y", "tool": "task review {input}"}}})
        self.assertTrue(any("vira código de shell" in x for x in e), e)
        e = self.erros({"o": {"desc": "x", "a": {"desc": "y", "sh": "echo {pane}"}}})
        self.assertTrue(any("$WK_PANE" in x for x in e), e)

    def test_chaves_de_shell_sem_placeholder_sao_aceitas(self):
        self.assertEqual(self.erros({"o": {"desc": "x", "a": {"desc": "y", "sh": 'echo "${HOME}" {}'}}}), [])

    def test_estrutura(self):
        casos = {
            "precisa de exatamente uma ação": {"a": {"desc": "x", "api": "m", "sh": "true"}},
            "fn desconhecida": {"a": {"desc": "x", "fn": "nada"}},
            "pick desconhecido": {"a": {"desc": "x", "pick": "nada"}},
            "tecla inválida": {"ab": {"desc": "x", "fn": "send_prefix"}},
            "tecla reservada": {"/": {"desc": "x", "fn": "send_prefix"}},
            "placeholder desconhecido": {"a": {"desc": "x", "api": "m", "params": {"p": "{foo}"}}},
            "placeholder inválido": {"a": {"desc": "x", "confirm": "{pane!r}", "api": "m"}},
            "não existe no config": {"a": {"bind": "prefix+z"}},
            "só popup/plugin_action": {"a": {"bind": "prefix+y"}},
            "campos desconhecidos": {"a": {"desc": "x", "api": "m", "foo": 1}},
            "folha sem desc": {"a": {"api": "m"}},
            "grupo sem desc": {"g": {"a": {"desc": "x", "api": "m"}}},
            "não pode ter subgrupos": {"g": {"desc": "g", "sticky": True, "s": {"desc": "s", "a": {"desc": "x", "api": "m"}}}},
            "não existe em": {"a": {"desc": "x", "script": ["nao-existe.py"]}},
            "pattern inválido": {"a": {"desc": "x", "api": "m", "prompt": "?", "pattern": "("}},
            "não cabem no popup": {"g": {"desc": "g", **{c: {"desc": c, "api": "m"} for c in "abcdefghijklmnopq"}}},
            "ação nativa desconhecida": {"a": {"desc": "x", "nativo": "switch_tab"}},
        }
        for esperado, arvore in casos.items():
            with self.subTest(esperado):
                self.assertTrue(any(esperado in x for x in self.erros(arvore)), self.erros(arvore))

    def test_bind_de_outro_plugin_e_action_inexistente(self):
        self.assertEqual(self.erros({"a": {"bind": "prefix+x"}}), [])
        e = self.erros({"a": {"bind": "prefix+shift+h"}}, acoes={"outra": {}})
        self.assertTrue(any("não existe no herdr-plugin.toml" in x for x in e), e)

    def test_aviso_de_duplicada(self):
        _, avisos = wk.check({"a": {"desc": "x", "tool": "/opt/homebrew/bin/lazygit"}}, binds_fixture(), {}, base=PLUGIN)
        self.assertTrue(any("use bind" in a for a in avisos), avisos)


# ── segurança: placeholders, env e injeção ────────────────────────────────────
class TestSeguranca(unittest.TestCase):
    def ctx(self, **kw):
        c = wk.Ctx.de_json({"focused_pane_id": "w1:p1", "tab_id": "w1:t1", "workspace_id": "w1",
                            "focused_pane_cwd": tempfile.gettempdir()})
        c.update(kw)
        return c

    def test_input_malicioso_nao_executa(self):
        with tempfile.TemporaryDirectory() as d:
            alvo = os.path.join(d, "PWNED")
            saida = os.path.join(d, "args")
            ctx = self.ctx(cwd=d, input=f'a/b 1; touch {alvo}; $(touch {alvo}) `touch {alvo}`')
            folha = {"desc": "x", "sh": f'set -f; printf "%s\\n" $WK_INPUT > {saida}'}
            self.assertIsNone(wk.executar(folha, ctx))
            self.assertFalse(os.path.exists(alvo), "o texto digitado virou comando")
            with open(saida) as f:
                self.assertIn("a/b", f.read().split())

    def test_fmt_so_em_argv_e_vazio_vira_none(self):
        ctx = self.ctx(input="")
        self.assertEqual(wk.fmt({"label": "{input}", "id": "{pane}", "n": 1}, ctx, vazio_none=True),
                         {"label": None, "id": "w1:p1", "n": 1})
        self.assertEqual(wk.fmt(["--branch", "{input}"], self.ctx(input="x; rm -rf ~")), ["--branch", "x; rm -rf ~"])

    def test_env_leva_contexto(self):
        e = self.ctx(input="olá").env()
        self.assertEqual((e["WK_PANE"], e["WK_INPUT"], e["WK_DIR"]), ("w1:p1", "olá", wk.DIR))
        self.assertEqual(json.loads(e["HERDR_PLUGIN_CONTEXT_JSON"])["focused_pane_id"], "w1:p1")

    def test_sem_pane_nao_executa(self):
        ctx = self.ctx(pane="")
        self.assertIn("pane focada", wk.executar({"desc": "x", "api": "pane.close", "params": {"pane_id": "{pane}"}}, ctx))

    def test_clean_tira_escapes(self):
        sujo = "ok\x1b]52;c;ZXZpbA==\x07\x1b[2K\r\tfim\x9b"
        limpo = hlib.clean(sujo)
        self.assertNotIn("\x1b", limpo)
        self.assertNotIn("\t", limpo)
        self.assertNotIn("\x9b", limpo)
        self.assertTrue(limpo.startswith("ok") and limpo.endswith("fim "))

    def test_erro_vazio_vira_nome_da_excecao(self):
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

    def test_popup_vira_tool_com_o_comando_do_config(self):
        self.assertIsNone(wk.executar({"bind": "prefix+ctrl+g"}, self.ctx))
        spec, _ = self.specs[0]
        self.assertEqual(spec["api"], "plugin.pane.open")
        self.assertEqual(spec["params"]["entrypoint"], "tool")
        self.assertEqual(spec["params"]["env"]["TOOL_CMD"], "/opt/homebrew/bin/lazygit")
        self.assertEqual(spec["params"]["env"]["WK_PANE"], "w1:p1")

    def test_action_deste_plugin_roda_o_comando_do_manifesto(self):
        self.assertIsNone(wk.executar({"bind": "prefix+shift+h"}, self.ctx))
        spec, env = self.specs[0]
        self.assertEqual(spec["argv"], ["bash", "attention.sh"])
        self.assertEqual(json.loads(env["HERDR_PLUGIN_CONTEXT_JSON"])["focused_pane_id"], "w1:p1")

    def test_action_de_outro_plugin_usa_invoke_com_contexto(self):
        wk.executar({"bind": "prefix+x"}, self.ctx)
        spec, _ = self.specs[0]
        self.assertEqual(spec["api"], "plugin.action.invoke")
        self.assertEqual(spec["params"]["context"]["focused_pane_id"], "w1:p1")

    def test_atalho_legivel(self):
        self.assertEqual(wk.atalho_legivel("prefix+ctrl+g"), "^b ^g")
        self.assertEqual(wk.atalho_legivel("prefix+shift+h"), "^b H")


# ── hlib.api contra um socket falso ───────────────────────────────────────────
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
                time.sleep(0.5)  # não responde (timeout)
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

    def test_ok_e_erro_com_codigo(self):
        self.usar(lambda r: {"id": r["id"], "result": {"x": 1}} if r["method"] == "a"
                  else {"id": r["id"], "error": {"code": "ui_busy", "message": "ocupado"}})
        self.assertEqual(hlib.api("a"), {"x": 1})
        with self.assertRaises(hlib.HerdrError) as cm:
            hlib.api("b")
        self.assertEqual(cm.exception.code, "ui_busy")

    def test_resposta_trocada(self):
        self.usar(lambda r: {"id": "outro", "result": {}})
        with self.assertRaises(hlib.HerdrError):
            hlib.api("a")

    def test_timeout(self):
        self.usar(lambda r: None)
        t = time.monotonic()
        with self.assertRaises(hlib.HerdrError) as cm:
            hlib.api("a", timeout=0.1)
        self.assertEqual(cm.exception.code, "socket")
        self.assertLess(time.monotonic() - t, 0.4)


class TestAposSair(unittest.TestCase):
    def setUp(self):
        self.chamadas, self.avisos = [], []
        self._api, self._notif = hlib.api, hlib.notificar
        hlib.notificar = lambda t, c="": self.avisos.append((t, c))
        p = subprocess.Popen(["true"])
        p.wait()
        self.morto = p.pid

    def tearDown(self):
        hlib.api, hlib.notificar = self._api, self._notif

    def test_repete_so_em_ui_busy(self):
        def api(m, p=None):
            self.chamadas.append(m)
            if len(self.chamadas) < 3:
                raise hlib.HerdrError("ui_busy", "ocupado")
            return {}
        hlib.api = api
        hlib._rodar_apos_sair(self.morto, {"api": "plugin.pane.open", "params": {}})
        self.assertEqual(len(self.chamadas), 3)
        self.assertEqual(self.avisos, [])

    def test_outro_erro_avisa_uma_vez(self):
        def api(m, p=None):
            self.chamadas.append(m)
            raise hlib.HerdrError("plugin_not_found", "sem plugin")
        hlib.api = api
        hlib._rodar_apos_sair(self.morto, {"api": "plugin.pane.open", "params": {}})
        self.assertEqual(len(self.chamadas), 1)
        self.assertEqual(len(self.avisos), 1)

    def test_comando_que_falha_sem_ui_busy_nao_repete(self):
        with tempfile.TemporaryDirectory() as d:
            conta = os.path.join(d, "n")
            hlib._rodar_apos_sair(self.morto, {"argv": ["/bin/bash", "-c", f"echo x >> {conta}; exit 3"]})
            with open(conta) as f:
                self.assertEqual(len(f.read().split()), 1)
        self.assertEqual(len(self.avisos), 1)


# ── ações que mudam o foco rodam depois que o menu fecha ──────────────────────
class TestFocoDepois(unittest.TestCase):
    def setUp(self):
        self.specs = []
        self._apos, self._api = hlib.apos_sair, wk.api
        hlib.apos_sair = lambda spec, env=None: self.specs.append(spec)
        self.ctx = wk.Ctx.de_json({"focused_pane_id": "w1:p1", "tab_id": "w1:t1", "workspace_id": "w1",
                                   "focused_pane_cwd": "/tmp"})

    def tearDown(self):
        hlib.apos_sair, wk.api = self._apos, self._api

    def test_mudar_foco_fecha_o_menu_antes(self):
        for folha in ({"desc": "x", "api": "tab.focus", "params": {"tab_id": "w1:t2"}},
                      {"desc": "x", "api": "workspace.create", "params": {"label": "n", "focus": True}},
                      {"desc": "x", "api": "pane.split", "params": {"target_pane_id": "{pane}"}, "depois": True},
                      {"desc": "x", "herdr": ["worktree", "create", "--focus"], "depois": True}):
            with self.subTest(folha):
                self.specs.clear()
                wk.api = lambda *a, **k: self.fail("rodou com o menu aberto")
                self.assertIs(wk.executar(folha, self.ctx), wk.FECHAR)
                self.assertEqual(len(self.specs), 1)

    def test_acao_nativa_roda_no_cliente_depois_do_menu(self):
        wk.api = lambda *a, **k: self.fail("rodou com o menu aberto")
        self.assertIs(wk.executar({"desc": "x", "nativo": "copy_mode"}, self.ctx), wk.FECHAR)
        self.assertEqual(self.specs, [{"api": "client.action.invoke", "params": {"action": "copy_mode"}}])

    def test_sem_mudar_foco_roda_na_hora(self):
        chamadas = []
        wk.api = lambda m, p=None: chamadas.append(m) or {}
        self.assertIsNone(wk.executar({"desc": "x", "api": "pane.zoom", "params": {"pane_id": "{pane}"}}, self.ctx))
        self.assertEqual(chamadas, ["pane.zoom"])
        self.assertEqual(self.specs, [])

    def test_workspace_step_foca_e_reabre_o_menu_no_destino(self):
        def api(m, p=None):
            if m == "workspace.list":
                return {"workspaces": [{"workspace_id": "w1", "number": 1, "active_tab_id": "w1:t1", "label": "um"},
                                       {"workspace_id": "w2", "number": 2, "active_tab_id": "w2:t9", "label": "dois"}]}
            if m == "layout.export":
                return {"layout": {"focused_pane_id": "w2:p7"}}
            self.fail(f"api inesperada {m}")
        wk.api = api
        self.assertIs(wk.executar({"desc": "x", "fn": "workspace_step", "arg": 1}, self.ctx), wk.FECHAR)
        foco, reabre = self.specs[0]["seq"]
        self.assertEqual(foco, {"api": "workspace.focus", "params": {"workspace_id": "w2"}})
        self.assertEqual(reabre["params"]["entrypoint"], "whichkey")
        self.assertEqual(reabre["params"]["env"]["WK_START"], "w")
        self.assertEqual(json.loads(reabre["params"]["env"]["WK_CTX"])["focused_pane_id"], "w2:p7")


# ── docs ──────────────────────────────────────────────────────────────────────
class TestDoc(unittest.TestCase):
    def test_readme_em_dia(self):
        if not os.path.exists(wk.README):
            self.skipTest("README do dotfiles não encontrado")
        with open(wk.README, encoding="utf-8") as f:
            atual = f.read()
        tabela = wk.doc(carregar(os.path.join(PLUGIN, "whichkey.toml")))
        self.assertEqual(wk.doc_no_readme(atual, tabela), atual, "rode: whichkey.py doc --write")

    def test_marcadores_obrigatorios_e_pipe_escapado(self):
        with self.assertRaises(ValueError):
            wk.doc_no_readme("sem marcadores", "x")
        self.assertIn("a \\| b", wk.doc({"a": {"desc": "a | b", "api": "m"}}))


if __name__ == "__main__":
    unittest.main()
