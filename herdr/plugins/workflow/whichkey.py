"""herdr which-key: ctrl+a opens a panel with mnemonic groups (w workspaces, p panes, g git…);
one letter enters a group and another runs an action, with the map always visible. `/` searches any command.
The tree lives in whichkey.toml (format documented at its top).

    whichkey.py menu                       the panel (runs in the popup; context in WK_CTX)
    whichkey.py pick <type>                fzf picker (workspace|tab|agent|worktree-open|worktree-remove)
    whichkey.py check [--json] [--notify]  validates the tree (and the binds against config.toml); error = exit 1
    whichkey.py doc [--write|--check]      markdown table of the menu (in the dotfiles README, between markers)

Runs with /opt/homebrew/bin/python3 -I -S. Variables for tests: WK_TREE (tree), WK_HERDR_CONFIG
(herdr config.toml), WK_README (README), HERDR_SOCKET_PATH / HERDR_BIN_PATH (herdr session).
"""
import os
import sys

# menu: switch to raw mode before anything else, without discarding what was typed while the popup opened
# (TCSANOW instead of tty.setraw's default TCSAFLUSH)
if __name__ == "__main__" and sys.argv[1:2] == ["menu"] and sys.stdin.isatty():
    import termios
    import tty
    _TTY_ANTIGO = termios.tcgetattr(0)
    tty.setraw(0, termios.TCSANOW)

import json  # noqa: E402
import re  # noqa: E402
import select  # noqa: E402
import string  # noqa: E402
import termios  # noqa: E402
import tomllib  # noqa: E402
import tty  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import hlib  # noqa: E402
from hlib import R, HerdrError, api, clean, fg, rgb  # noqa: E402

DIR = hlib.DIR
ARVORE = os.environ.get("WK_TREE") or os.path.join(DIR, "whichkey.toml")
CONFIG = os.environ.get("WK_HERDR_CONFIG") or os.path.expanduser("~/.config/herdr/config.toml")
MANIFESTO = os.path.join(DIR, "herdr-plugin.toml")
README = os.environ.get("WK_README") or os.path.realpath(os.path.join(DIR, "..", "..", "..", "README.md"))
LARGURA, ALTURA = 62, 22  # popup size (herdr-plugin.toml, [[panes]] whichkey)

ACOES = ("herdr", "api", "sh", "tool", "script", "pick", "fn", "info", "bind", "popup", "native")
COMUNS = {"desc", "prompt", "default", "allow_empty", "pattern", "confirm", "stay"}
CAMPOS = {"herdr": {"timeout", "after"}, "api": {"params", "after"}, "sh": {"timeout"},
          "tool": {"width", "height"}, "script": {"detach"}, "pick": {"width", "height"},
          "fn": {"arg"}, "info": set(), "bind": {"width", "height"}, "popup": {"env", "width", "height"},
          "native": set()}
PLACEHOLDERS = {"pane", "tab", "workspace", "cwd", "input", "pane_label", "tab_label", "workspace_label", "dir"}
PICKS = {"workspace", "tab", "agent", "worktree-open", "worktree-remove"}
# Native herdr actions ([keys] in config.toml) that client.action.invoke accepts (local herdr build;
# see README). The numbered ones (switch_tab…) have their own API: tab.focus, workspace.focus, agent.focus.
NATIVE = {
    "help", "settings", "workspace_picker", "toggle_sidebar_focus", "goto", "new_workspace", "new_worktree", "open_worktree",
    "remove_worktree", "rename_workspace", "close_workspace", "previous_workspace", "next_workspace",
    "previous_agent", "next_agent", "new_tab", "rename_tab", "previous_tab", "next_tab", "move_tab_previous",
    "move_tab_next", "close_tab", "rename_pane", "edit_scrollback", "clear_pane", "copy_mode",
    "focus_pane_left", "focus_pane_down", "focus_pane_up", "focus_pane_right", "swap_pane_left",
    "swap_pane_down", "swap_pane_up", "swap_pane_right", "last_pane", "cycle_pane_next",
    "cycle_pane_previous", "split_vertical", "split_horizontal", "close_pane", "zoom", "resize_mode",
    "resize_pane_left", "resize_pane_down", "resize_pane_up", "resize_pane_right", "toggle_sidebar",
    "reload_config", "open_notification_target", "detach",
    "move_pane_left", "move_pane_down", "move_pane_up", "move_pane_right",
}
RESERVADAS = {"/"}
MOSTRA = {"ctrl+a": "^a"}  # how the key shows in the panel
SETAS = {"left": "h", "down": "j", "up": "k", "right": "l"}
# a herdr popup belongs to the tab where it opened: changing focus while it is open orphans it (see hlib.py).
# These actions only run after the menu closes.
MUDA_FOCO = {"workspace.focus", "tab.focus", "agent.focus", "pane.focus"}
FECHAR = object()  # executar(): action scheduled for after the menu; closes even in a sticky group
SHELL_PH = re.compile(r"\{(" + "|".join(sorted(PLACEHOLDERS)) + r")\}")


# ── tree, config and manifest ─────────────────────────────────────────────────
def eh_folha(no):
    return any(a in no for a in ACOES)


def filhos(no):
    return [(k, v) for k, v in no.items() if isinstance(v, dict)]


def acao_de(no):
    return next(a for a in ACOES if a in no)


_cache = {}


def carregar_toml(caminho):
    if caminho not in _cache:
        with open(caminho, "rb") as f:
            _cache[caminho] = tomllib.load(f)
    return _cache[caminho]


def bindings():
    """[[keys.command]] from the herdr config.toml, by key."""
    try:
        cfg = carregar_toml(CONFIG)
    except (OSError, tomllib.TOMLDecodeError):
        return {}
    return {c["key"]: c for c in cfg.get("keys", {}).get("command", []) if "key" in c}


def prefixo():
    try:
        return carregar_toml(CONFIG).get("keys", {}).get("prefix", "ctrl+b")
    except (OSError, tomllib.TOMLDecodeError):
        return "ctrl+b"


def acoes_plugin():
    try:
        return {a["id"]: a for a in carregar_toml(MANIFESTO).get("actions", [])}
    except (OSError, tomllib.TOMLDecodeError):
        return {}


def acorde(k):
    """'ctrl+g' -> '^g', 'shift+h' -> 'H', 'space' -> '␣'."""
    partes = k.split("+")
    tecla = partes[-1]
    if tecla == "space":
        tecla = "␣"
    if "shift" in partes[:-1] and len(tecla) == 1:
        tecla = tecla.upper()
    return ("^" if "ctrl" in partes[:-1] else "") + ("⌥" if "alt" in partes[:-1] else "") + tecla


def atalho_legivel(k):
    if k.startswith("prefix+"):
        return f"{acorde(prefixo())} {acorde(k[len('prefix+'):])}"
    return acorde(k)


def descricao(k, v):
    if "desc" in v:
        return v["desc"]
    if "bind" in v:
        return bindings().get(v["bind"], {}).get("description", v["bind"])
    return k


# ── context (focused pane/tab/workspace) ──────────────────────────────────────
class Ctx(dict):
    """Leaf placeholders: {pane} {tab} {workspace} {cwd} {input} {pane_label} {tab_label}
    {workspace_label} {dir}. They only go into argv/params/env — never into a shell string."""

    erro = None

    def __missing__(self, k):
        return "{" + k + "}"

    @classmethod
    def de_json(cls, raw):
        return cls(pane=raw.get("focused_pane_id") or "", tab=raw.get("tab_id") or "",
                   workspace=raw.get("workspace_id") or "",
                   cwd=raw.get("focused_pane_cwd") or raw.get("workspace_cwd") or "",
                   tab_label=raw.get("tab_label") or "", workspace_label=raw.get("workspace_label") or "",
                   pane_label="", input="", dir=DIR)

    @classmethod
    def carregar(cls):
        try:
            raw = json.loads(os.environ.get("WK_CTX") or "{}")
        except ValueError:
            raw = {}
        c = cls.de_json(raw if isinstance(raw, dict) else {})
        c.atualizar(refocar=not c["pane"])
        return c

    def atualizar(self, refocar=True):
        """Re-reads the tab's focused pane (it changes after focus/split/move) and the labels."""
        try:
            if refocar and self["tab"]:
                self["pane"] = api("layout.export", {"tab_id": self["tab"]})["layout"]["focused_pane_id"]
            if self["pane"]:
                p = api("pane.get", {"pane_id": self["pane"]})["pane"]
                self.update(tab=p["tab_id"], workspace=p["workspace_id"],
                            pane_label=p.get("label") or p.get("terminal_title_stripped") or p["pane_id"],
                            cwd=p.get("foreground_cwd") or p.get("cwd") or self["cwd"])
            self.erro = None
        except (HerdrError, KeyError) as e:
            self.erro = str(e) or type(e).__name__

    def plugin_json(self):  # the same format herdr hands to plugin actions
        return json.dumps({"focused_pane_id": self["pane"], "tab_id": self["tab"], "workspace_id": self["workspace"],
                           "focused_pane_cwd": self["cwd"], "workspace_cwd": self["cwd"],
                           "tab_label": self["tab_label"], "workspace_label": self["workspace_label"]})

    def vars(self):
        v = {"WK_" + k.upper(): str(self[k]) for k in sorted(PLACEHOLDERS)}
        v["WK_CTX"] = self.plugin_json()
        return v

    def env(self):
        return dict(os.environ, PATH=hlib.PATH, HERDR_PLUGIN_CONTEXT_JSON=self.plugin_json(), **self.vars())


def fmt(v, ctx, vazio_none=False):
    """Fills placeholders in argv/params/env/text strings (never in shell)."""
    if isinstance(v, str):
        s = v.format_map(ctx)
        return None if vazio_none and s == "" else s
    if isinstance(v, list):
        return [fmt(x, ctx, vazio_none) for x in v]
    if isinstance(v, dict):
        return {k: fmt(x, ctx, vazio_none) for k, x in v.items()}
    return v


def usa_pane(folha):
    textos = json.dumps({k: folha.get(k) for k in ("herdr", "api", "params", "script", "popup", "env", "confirm")})
    return "{pane}" in textos or "{pane_label}" in textos


# ── internal actions (fn = "..." leaves) ──────────────────────────────────────
def _tabs(ctx):
    return sorted(api("tab.list", {"workspace_id": ctx["workspace"]})["tabs"], key=lambda t: t["number"])


def _indice(itens, chave, valor, oque):
    for i, x in enumerate(itens):
        if x[chave] == valor:
            return i
    raise HerdrError("context", f"current {oque} not found")


def fn_send_prefix(ctx, _):
    api("pane.send_keys", {"pane_id": ctx["pane"], "keys": ["ctrl+a"]})


def fn_tab_move(ctx, passo):
    tabs = _tabs(ctx)
    i = _indice(tabs, "tab_id", ctx["tab"], "tab")
    novo = max(0, min(len(tabs) - 1, i + int(passo)))
    if novo != i:
        api("tab.move", {"tab_id": ctx["tab"], "insert_index": novo})


def fn_tab_goto(ctx, n):
    tabs = _tabs(ctx)
    if int(n) > len(tabs):
        raise HerdrError("tab", f"this workspace only has {len(tabs)} tabs")
    hlib.apos_sair({"api": "tab.focus", "params": {"tab_id": tabs[int(n) - 1]["tab_id"]}})
    return FECHAR


def fn_workspace_step(ctx, passo):
    """Goes to the neighboring workspace and reopens the menu there, in group w (j/k keep working)."""
    wss = sorted(api("workspace.list")["workspaces"], key=lambda w: w["number"])
    destino = wss[(_indice(wss, "workspace_id", ctx["workspace"], "workspace") + int(passo)) % len(wss)]
    tab = destino.get("active_tab_id") or ""
    novo = Ctx.de_json({"tab_id": tab, "workspace_id": destino["workspace_id"],
                        "workspace_label": destino.get("label") or ""})
    if tab:
        novo["pane"] = api("layout.export", {"tab_id": tab})["layout"]["focused_pane_id"]
    hlib.apos_sair({"seq": [
        {"api": "workspace.focus", "params": {"workspace_id": destino["workspace_id"]}},
        {"api": "plugin.pane.open", "params": reabrir_menu(novo, "w")},
    ]})
    return FECHAR


def reabrir_menu(ctx, grupo=""):
    env = {"WK_CTX": ctx.plugin_json(), "WK_START": grupo}
    if os.environ.get("WK_TREE"):
        env["WK_TREE"] = os.environ["WK_TREE"]
    return {"plugin_id": hlib.PLUGIN, "entrypoint": "whichkey", "focus": True, "env": env}


FN = {"send_prefix": fn_send_prefix, "tab_move": fn_tab_move, "tab_goto": fn_tab_goto,
      "workspace_step": fn_workspace_step}


# ── running leaves ────────────────────────────────────────────────────────────
def script_argv(cmd):
    p = cmd[0]
    if p.endswith(".py") and not p.startswith("/"):
        return [*hlib.PY, os.path.join(DIR, p), *cmd[1:]]
    if p.endswith(".sh") and not p.startswith("/"):
        return ["/bin/bash", os.path.join(DIR, p), *cmd[1:]]
    return cmd


def abrir_popup(entrypoint, env, largura=None, altura=None):
    params = {"plugin_id": hlib.PLUGIN, "entrypoint": entrypoint, "focus": True, "env": env}
    if largura is not None:
        params["width"] = largura
    if altura is not None:
        params["height"] = altura
    hlib.apos_sair({"api": "plugin.pane.open", "params": params})


def abrir_tool(ctx, comando, largura="90%", altura="90%"):
    """Shell command in a large popup, in the pane's cwd. The command comes from the TOML/config, without
    placeholders; the values arrive through WK_* in the environment."""
    env = {**ctx.vars(), "TOOL_CMD": comando, "TOOL_CWD": ctx["cwd"] or os.path.expanduser("~")}
    abrir_popup("tool", env, largura, altura)


def rodar(argv, ctx, cwd, timeout=30):
    import subprocess
    try:
        r = subprocess.run(argv, env=ctx.env(), cwd=cwd or None, capture_output=True, text=True,
                           timeout=timeout, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return f"did not finish in {timeout}s"
    if r.returncode != 0:
        return (hlib.sem_cor(r.stderr or r.stdout).strip().splitlines() or [f"exited with {r.returncode}"])[-1]
    return None


def executar_bind(folha, ctx):
    b = bindings().get(folha["bind"])
    if not b:
        return f"shortcut {folha['bind']} does not exist in config.toml"
    tipo = b.get("type")
    if tipo == "popup":
        abrir_tool(ctx, b["command"], folha.get("width", b.get("width", "90%")),
                   folha.get("height", b.get("height", "90%")))
        return None
    if tipo == "plugin_action":
        plug, _, acao = b["command"].rpartition(".")
        if plug == hlib.PLUGIN:  # runs this plugin's action directly, with the pane context
            a = acoes_plugin().get(acao)
            if not a:
                return f"action {acao} does not exist in herdr-plugin.toml"
            hlib.apos_sair({"argv": a["command"], "cwd": DIR}, env=ctx.env())
        else:
            ctxj = json.loads(ctx.plugin_json())
            hlib.apos_sair({"api": "plugin.action.invoke",
                            "params": {"plugin_id": plug, "action_id": acao, "context": ctxj}})
        return None
    return f"shortcut {folha['bind']} is of type {tipo}, not supported"


WORKTREE = ("worktree-open", "worktree-remove")


def worktrees(ctx, tipo):
    """The worktrees the picker lists: to remove, only the linked ones open as a workspace (herdr removes no other).
    None: a HerdrError that says so."""
    wts = hlib.cli("worktree", "list", "--workspace", ctx["workspace"]).get("worktrees", [])
    if not wts:
        raise HerdrError("worktree", "no worktrees in this workspace")
    if tipo == "worktree-remove":
        wts = [w for w in wts if w.get("open_workspace_id") and w.get("is_linked_worktree", True)]
        if not wts:
            raise HerdrError("worktree", "no worktree is open as a workspace; nothing to remove")
    return wts


def executar(folha, ctx):
    """Runs a leaf. Returns an error message (str) or None."""
    try:
        if usa_pane(folha) and not ctx["pane"]:
            return "don't know which pane is focused" + (f" ({ctx.erro})" if ctx.erro else "")
        acao = acao_de(folha)
        if acao == "bind":
            return executar_bind(folha, ctx)
        if acao == "native":  # the client runs the action as if the key were pressed: only with the menu closed
            hlib.apos_sair({"api": "client.action.invoke", "params": {"action": folha["native"]}})
            return FECHAR
        if acao == "api":
            params = fmt(folha.get("params", {}), ctx, vazio_none=True)
            if folha.get("after") or folha["api"] in MUDA_FOCO or (
                    params.get("focus") and folha["api"] in ("workspace.create", "tab.create")):
                hlib.apos_sair({"api": folha["api"], "params": params})
                return FECHAR
            api(folha["api"], params)
        elif acao == "herdr":
            args = fmt(folha["herdr"], ctx)
            if folha.get("after"):
                hlib.apos_sair({"argv": [hlib.HERDR, *args]})
                return FECHAR
            hlib.cli(*args, timeout=folha.get("timeout", 30))
        elif acao == "fn":
            return FN[folha["fn"]](ctx, folha.get("arg"))
        elif acao == "sh":
            return rodar(["/bin/bash", "-o", "pipefail", "-c", folha["sh"]], ctx, ctx["cwd"],
                         timeout=folha.get("timeout", 30))
        elif acao == "script":
            argv = script_argv(fmt(folha["script"], ctx))
            if folha.get("detach"):  # opens its own popup: only after this one closes
                hlib.apos_sair({"argv": argv, "cwd": DIR}, env=ctx.env())
                return None
            return rodar(argv, ctx, DIR)
        elif acao == "tool":
            abrir_tool(ctx, folha["tool"], folha.get("width", "90%"), folha.get("height", "90%"))
        elif acao == "pick":
            import shlex
            if folha["pick"] in WORKTREE:  # nothing to pick: said in the footer, no popup
                worktrees(ctx, folha["pick"])
            abrir_tool(ctx, shlex.join([*hlib.PY, os.path.join(DIR, "whichkey.py"), "pick", folha["pick"]]),
                       folha.get("width", "80%"), folha.get("height", "75%"))
        elif acao == "popup":
            abrir_popup(folha["popup"], fmt(folha.get("env", {}), ctx), folha.get("width"), folha.get("height"))
    except Exception as e:  # noqa: BLE001 — any failure becomes a footer message
        return str(e) or type(e).__name__
    return None


# ── keyboard ──────────────────────────────────────────────────────────────────
NOMES = {b"\x7f": "bs", b"\x08": "bs", b"\r": "enter", b"\n": "enter", b"\t": "tab",
         b"\x01": "ctrl+a", b"\x15": "ctrl+u", b"\x03": "esc"}
FINAIS = {"A": "up", "B": "down", "C": "right", "D": "left"}


def parse_teclas(buf):
    """bytes -> (keys, incomplete rest). Rest = lone ESC, CSI/SS3 without a final byte, or split UTF-8."""
    out, i = [], 0
    while i < len(buf):
        b = buf[i]
        if b == 0x1b:
            if i + 1 == len(buf):
                return out, buf[i:]
            if buf[i + 1] in (0x5b, 0x4f):  # ESC [  /  ESC O
                j = i + 2
                while j < len(buf) and not (0x40 <= buf[j] <= 0x7e):
                    j += 1
                if j >= len(buf):
                    return out, buf[i:]
                out.append(FINAIS.get(chr(buf[j]), "unknown"))  # Home, Delete, PgUp, F1…: ignored
                i = j + 1
                continue
            out.append("esc")  # ESC + key (alt+x): closes
            i += 1
            continue
        nome = NOMES.get(bytes([b]))
        if nome:
            out.append(nome)
            i += 1
            continue
        n = 1 if b < 0x80 else 2 if b < 0xe0 else 3 if b < 0xf0 else 4
        if i + n > len(buf):
            return out, buf[i:]
        out.append(buf[i:i + n].decode("utf-8", "replace"))
        i += n
    return out, b""


class Teclado:
    """Keys from the tty in raw mode; accepts type-ahead (several keys in one read)."""

    def __init__(self, fd):
        self.fd, self.fila, self.resto = fd, [], b""

    def __iter__(self):
        return self

    def __next__(self):
        while not self.fila:
            self._ler()
        return self.fila.pop(0)

    def _ler(self):
        buf = os.read(self.fd, 64)
        if not buf:
            self.fila.append("eof")
            return
        teclas, self.resto = parse_teclas(self.resto + buf)
        self.fila += teclas
        while self.resto:  # split sequence: waits 30 ms for the rest
            if not select.select([self.fd], [], [], 0.03)[0]:
                self.fila.append("esc" if self.resto == b"\x1b" else "unknown")
                self.resto = b""
                break
            mais = os.read(self.fd, 64)
            if not mais:
                self.fila.append("eof")
                self.resto = b""
                break
            teclas, self.resto = parse_teclas(self.resto + mais)
            self.fila += teclas

    def descartar(self):
        """Throws away type-ahead (before confirming something destructive)."""
        self.fila.clear()
        self.resto = b""
        try:
            termios.tcflush(self.fd, termios.TCIFLUSH)
        except termios.error:
            pass  # not a tty (tests)
        while select.select([self.fd], [], [], 0)[0]:  # what was already in the kernel buffer
            if not os.read(self.fd, 64):
                break


# ── panel ─────────────────────────────────────────────────────────────────────
def rodape_padrao():
    return f"{fg('dim')} esc close · ⌫ back · / search{R}"


def itens_do_grupo(no):
    itens = []
    for k, v in filhos(no):
        grupo = not eh_folha(v)
        dica = atalho_legivel(v["bind"]) if "bind" in v else ""
        itens.append((MOSTRA.get(k, k), ("+" if grupo else "") + clean(descricao(k, v)), grupo, dica))
    return itens


def tela(caminho, no, rodape="", corpo=None, cursor=False):
    """cursor: a body line saved the cursor (ESC 7) where typing goes; it comes back there after the footer.
    Redraws over the old frame (each line erases its own tail, then the rest of the screen) inside a
    synchronized update, instead of clearing first: no flicker per key. Every line is cut to the popup's
    width, so nothing wraps and pushes the panel down."""
    cols = colunas()
    out = ["\x1b[?2026h\x1b[H\x1b[?25l"]
    trilha = f"{fg('accent', True)} ctrl+a{R}"
    for k, d in caminho:
        trilha += f"{fg('dim')} › {R}{fg('accent', True)}{MOSTRA.get(k, k)}{R} {fg('mauve')}{clean(d)}{R}"
    out.append(trilha + "\n\n")
    if corpo is not None:
        out += [f" {linha}\n" for linha in corpo]
    else:
        itens = itens_do_grupo(no)
        kw = max([len(k) for k, *_ in itens] or [1])
        vis = [hlib.largura(d) + kw + 4 + (hlib.largura(h) + 2 if h else 0) for _, d, _, h in itens]
        largura_item = max(vis or [10]) + 2
        ncol = max(1, min(3, (cols - 1) // largura_item)) if len(itens) > 9 else 1
        nlin = -(-len(itens) // ncol)
        for r in range(nlin):
            linha = ""
            for c in range(ncol):
                idx = c * nlin + r
                if idx >= len(itens):
                    break
                k, d, grupo, dica = itens[idx]
                cel = f" {fg('accent', True)}{k:>{kw}}{R} {fg('dim')}→{R} {fg('mauve' if grupo else 'text')}{d}{R}"
                if dica:
                    cel += f"  {fg('dim')}{dica}{R}"
                linha += cel + " " * (largura_item - vis[idx])
            out.append(linha.rstrip() + "\n")
    out.append("\n" + (rodape or rodape_padrao()))
    linhas = "".join(out).split("\n")
    tela_ = "\x1b[K\r\n".join(hlib.cortar(linha, cols - 1) for linha in linhas)  # raw tty: \n needs \r
    tela_ += "\x1b[K\x1b[J"  # the footer's tail and whatever the old frame had below it
    if cursor:
        tela_ += "\x1b8\x1b[?25h"  # back to the input line, cursor shown
    sys.stdout.write(tela_ + "\x1b[?2026l")
    sys.stdout.flush()


def colunas():
    try:
        return os.get_terminal_size().columns
    except OSError:
        return LARGURA


def ler_texto(teclado, caminho, no, pergunta, inicial=""):
    texto = inicial
    while True:
        visivel = clean(texto)
        cabe = colunas() - 6  # " › " before it, the cursor after it, one column spare
        if hlib.largura(visivel) > cabe:  # long input: its end, where the cursor is
            while hlib.largura(visivel) > cabe - 1:
                visivel = visivel[1:]
            visivel = "…" + visivel
        tela(caminho, no, rodape=f"{fg('dim')} enter confirm · esc cancel{R}",
             corpo=[f"{fg('text')}{clean(pergunta)}{R}", "", f"{fg('accent', True)}›{R} {visivel}{R}\x1b7"], cursor=True)
        k = next(teclado)
        if k == "enter":
            return texto
        if k in ("esc", "eof"):
            return None
        if k == "bs":
            texto = texto[:-1]
        elif k == "ctrl+u":
            texto = ""
        elif len(k) == 1 and k.isprintable():
            texto += k


def acionar(alvo, k, caminho, ctx, teclado, fica=False):
    """Flow of a leaf (info, prompt, confirm, run). Returns (close?, footer)."""
    cam = caminho + [(k, descricao(k, alvo))]
    if "info" in alvo:
        tela(cam, alvo, corpo=[clean(fmt(x, ctx)) for x in alvo["info"]], rodape=f"{fg('dim')} any key goes back{R}")
        next(teclado)
        return False, ""
    ctx["input"] = ""
    if "prompt" in alvo:
        txt = ler_texto(teclado, cam, alvo, fmt(alvo["prompt"], ctx), fmt(alvo.get("default", ""), ctx))
        if txt is None:
            return False, ""
        txt = txt.strip()
        if not txt and not alvo.get("allow_empty"):
            return False, f"{fg('peach')} empty, nothing done{R}"
        if txt and alvo.get("pattern") and not re.fullmatch(alvo["pattern"], txt):
            return False, f"{fg('peach')} invalid format: {clean(txt)[:40]}{R}"
        ctx["input"] = txt
    if "confirm" in alvo:
        teclado.descartar()  # a type-ahead key does not confirm a destructive action
        tela(cam, alvo, rodape=f"{fg('dim')} y confirm · any other key cancels{R}",
             corpo=[f"{fg('peach')}⚠{R} {fg('text')}{clean(fmt(alvo['confirm'], ctx))}{R}"])
        if next(teclado).lower() != "y":
            return False, f"{fg('dim')} cancelled{R}"
    erro = executar(alvo, ctx)
    if erro is FECHAR:
        return True, ""
    if erro:
        return False, f"{fg('red')} ✗ {clean(erro)[:160]}{R}"
    if fica or alvo.get("stay"):
        ctx.atualizar()
        return False, f"{fg('green')} ✓ {clean(descricao(k, alvo))}{R}{fg('dim')} · esc close · ⌫ back{R}"
    return True, ""


def folhas(no, caminho=()):
    """(keys, path descriptions, leaf) for the whole subtree."""
    for k, v in filhos(no):
        if eh_folha(v):
            yield (*caminho, k), v
        else:
            yield from folhas(v, (*caminho, k))


def buscar(pilha, caminho, fd, antigo):
    """fzf with the current group's leaves; returns (stack, path, key) of the chosen one, or None."""
    base = pilha[-1]
    prefixo_teclas = " ".join(MOSTRA.get(k, k) for k, _ in caminho)
    achadas = []
    for teclas, folha in folhas(base):
        trilha, no = [], base
        for t in teclas[:-1]:
            no = no[t]
            trilha.append(clean(no.get("desc", t)))
        atalho = " ".join(["ctrl+a", *prefixo_teclas.split(), *(MOSTRA.get(t, t) for t in teclas)])
        achadas.append((teclas, atalho, " › ".join([*trilha, clean(descricao(teclas[-1], folha))])))
    largura = max((len(a) for _, a, _ in achadas), default=0)  # the descriptions start in one column
    linhas = [f"{json.dumps(list(teclas))}\t{rgb('accent', atalho.ljust(largura), True)}  {rgb('text', texto)}"
              for teclas, atalho, texto in achadas]
    termios.tcsetattr(fd, termios.TCSANOW, antigo)
    try:
        r = hlib.fzf(linhas, label="search commands", footer="enter run · esc back")
    finally:
        tty.setraw(fd, termios.TCSANOW)
    if not r:
        return None
    teclas = json.loads(r[1].split("\t")[0])
    pilha, caminho = list(pilha), list(caminho)
    for t in teclas[:-1]:
        pilha.append(pilha[-1][t])
        caminho.append((t, pilha[-1].get("desc", t)))
    return pilha, caminho, teclas[-1]


def menu():
    fd = sys.stdin.fileno()
    antigo = globals().get("_TTY_ANTIGO") or termios.tcgetattr(fd)
    tty.setraw(fd, termios.TCSANOW)
    teclado = Teclado(fd)
    try:
        arvore = carregar_toml(ARVORE)
        caminho, pilha = [], [arvore]
        for k in os.environ.get("WK_START", "").split():
            if isinstance(pilha[-1].get(k), dict) and not eh_folha(pilha[-1][k]):
                caminho.append((k, pilha[-1][k].get("desc", k)))
                pilha.append(pilha[-1][k])
        tela(caminho, pilha[-1])  # draws before reading the herdr context
        ctx = Ctx.carregar()
        rodape, desenhado = "", True  # the first frame is already on screen
        while True:
            no = pilha[-1]
            if not desenhado:
                tela(caminho, no, rodape)
            rodape, desenhado = "", False
            k = next(teclado)
            if k == "unknown":  # a key with no meaning here: nothing changes on screen
                desenhado = True
                continue
            if k in ("esc", "eof"):
                return
            if k == "bs":
                if len(pilha) == 1:
                    return
                pilha.pop()
                caminho.pop()
                continue
            if k == "/":
                achado = buscar(pilha, caminho, fd, antigo)
                if not achado:
                    continue
                pilha, caminho, k = achado
                no = pilha[-1]
            elif no.get("sticky") and k in SETAS:
                k = SETAS[k]
            alvo = no.get(k)
            if not isinstance(alvo, dict):
                rodape = f"{fg('peach')} {clean(k)} is not mapped here{R}{fg('dim')} · esc close · / search{R}"
                continue
            if not eh_folha(alvo):
                pilha.append(alvo)
                caminho.append((k, alvo.get("desc", k)))
                continue
            fechar, rodape = acionar(alvo, k, caminho, ctx, teclado, fica=bool(no.get("sticky")))
            if fechar:
                return
    except Exception as e:  # noqa: BLE001 — broken TOML etc.: show it instead of closing silently
        sys.stdout.write("\x1b[H\x1b[2J" + f"{fg('red', True)} which-key failed{R}\r\n\r\n "
                         + clean(f"{type(e).__name__}: {e}")[:300] + f"\r\n\r\n{fg('dim')} any key closes{R}")
        sys.stdout.flush()
        try:
            next(teclado)
        except Exception:  # noqa: BLE001
            pass
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, antigo)
        sys.stdout.write("\x1b[?25h")
        sys.stdout.flush()


# ── check ─────────────────────────────────────────────────────────────────────
def _campos_fmt(s):
    """Placeholder names in s; raises ValueError on an index/attribute/spec or an invalid key."""
    nomes = []
    for _, campo, spec, conv in string.Formatter().parse(s):
        if campo is None:
            continue
        if not campo or spec or conv or not campo.isidentifier():
            raise ValueError(f"invalid placeholder {{{campo}{'!' + conv if conv else ''}{':' + spec if spec else ''}}}")
        nomes.append(campo)
    return nomes


def _textos(v):
    if isinstance(v, str):
        yield v
    elif isinstance(v, list):
        for x in v:
            yield from _textos(x)
    elif isinstance(v, dict):
        for x in v.values():
            yield from _textos(x)


def check(arvore, binds, acoes, base=DIR):
    """Validates the tree. Returns (errors, warnings), each as 'keys: problem'."""
    erros, avisos = [], []
    comandos_bind = {b.get("command"): k for k, b in binds.items() if b.get("type") == "popup"}

    def visitar(no, caminho, sticky=False):
        itens = filhos(no)
        extras = set(no) - {k for k, _ in itens} - {"desc", "sticky"}
        if caminho and extras:
            erros.append(f"{caminho}: unknown fields in group: {sorted(extras)}")
        if caminho and "desc" not in no:
            erros.append(f"{caminho}: group without desc")
        if len(itens) + 4 > ALTURA - 2:
            erros.append(f"{caminho or 'root'}: {len(itens)} items don't fit in the popup ({ALTURA - 6} at most)")
        for k, v in itens:
            onde = f"{caminho} {k}".strip()
            if k in RESERVADAS:
                erros.append(f"{onde}: reserved key ({k} is search)")
            elif not (k in MOSTRA or (len(k) == 1 and k.isprintable() and not k.isspace())):
                erros.append(f"{onde}: invalid key {k!r} (a single key, or ctrl+a)")
            if not eh_folha(v):
                if sticky:
                    erros.append(f"{onde}: sticky group cannot have subgroups")
                visitar(v, onde, bool(v.get("sticky")))
                continue
            acoes_folha = [a for a in ACOES if a in v]
            if len(acoes_folha) != 1:
                erros.append(f"{onde}: needs exactly one action, has {acoes_folha}")
                continue
            a = acoes_folha[0]
            desconhecidos = set(v) - COMUNS - CAMPOS[a] - {a}
            if desconhecidos:
                erros.append(f"{onde}: unknown fields for {a}: {sorted(desconhecidos)}")
            if "desc" not in v and a != "bind":
                erros.append(f"{onde}: leaf without desc")
            if a in ("sh", "tool"):
                if not isinstance(v[a], str):
                    erros.append(f"{onde}: {a} must be a string")
                elif SHELL_PH.search(v[a]):
                    erros.append(f"{onde}: placeholder in {a} becomes shell code; use $WK_… "
                                 f"({SHELL_PH.search(v[a]).group(0)} → $WK_{SHELL_PH.search(v[a]).group(1).upper()})")
                if a == "tool" and v[a] in comandos_bind:
                    avisos.append(f"{onde}: same command as shortcut {comandos_bind[v[a]]}; use bind")
            for campo in ("herdr", "params", "script", "env", "confirm", "prompt", "default", "info"):
                for s in _textos(v.get(campo)):
                    try:
                        ruins = set(_campos_fmt(s)) - PLACEHOLDERS
                    except ValueError as e:
                        erros.append(f"{onde}: {campo}: {e}")
                        continue
                    if ruins:
                        erros.append(f"{onde}: {campo}: unknown placeholder {sorted(ruins)}")
            if a == "fn" and v["fn"] not in FN:
                erros.append(f"{onde}: unknown fn {v['fn']!r}")
            if a == "native" and v["native"] not in NATIVE:
                erros.append(f"{onde}: unknown native action {v['native']!r}")
            if a == "pick" and v["pick"] not in PICKS:
                erros.append(f"{onde}: unknown pick {v['pick']!r}")
            if a == "script":
                s0 = v["script"][0] if v["script"] else ""
                if not s0.startswith("/") and not os.path.exists(os.path.join(base, s0)):
                    erros.append(f"{onde}: script {s0!r} does not exist in {base}")
            if a == "bind":
                b = binds.get(v["bind"])
                if not b:
                    erros.append(f"{onde}: shortcut {v['bind']!r} does not exist in config.toml")
                elif b.get("type") not in ("popup", "plugin_action"):
                    erros.append(f"{onde}: shortcut {v['bind']!r} is {b.get('type')}, only popup/plugin_action")
                elif b.get("type") == "plugin_action":
                    plug, _, acao = b["command"].rpartition(".")
                    if plug == hlib.PLUGIN and acao not in acoes:
                        erros.append(f"{onde}: action {acao!r} does not exist in herdr-plugin.toml")
            if "pattern" in v:
                try:
                    re.compile(v["pattern"])
                except re.error as e:
                    erros.append(f"{onde}: invalid pattern: {e}")
            if sticky and k in "hjkl" and a == "info":
                erros.append(f"{onde}: in a sticky group h/j/k/l must be actions")
        for k, d, _, h in itens_do_grupo(no):
            # as tela() draws it: " k → desc  hint", cut at the popup's width - 1
            largura = len(k) + 4 + hlib.largura(d) + (hlib.largura(h) + 2 if h else 0)
            if largura > LARGURA - 1:
                erros.append(f"{caminho or 'root'} {k}: description {largura - (LARGURA - 1)} columns too long "
                             f"for the {LARGURA}-column popup (it would be cut with …)")

    visitar(arvore, "")
    return erros, avisos


# ── doc ───────────────────────────────────────────────────────────────────────
INICIO, FIM = "<!-- whichkey:begin -->", "<!-- whichkey:end -->"


def doc(arvore):
    linhas = ["| Keys | Action |", "| --- | --- |"]

    def esc(s):
        return s.replace("|", "\\|")

    def visitar(no, caminho):
        for k, v in filhos(no):
            teclas = f"{caminho} {MOSTRA.get(k, k)}".strip()
            if eh_folha(v):
                nativo = f" (`{atalho_legivel(v['bind'])}`)" if "bind" in v else ""
                linhas.append(f"| `ctrl+a {teclas}` | {esc(descricao(k, v))}{nativo} |")
            else:
                linhas.append(f"| `ctrl+a {teclas}` | **{esc(v.get('desc', k))}** |")
                visitar(v, teclas)

    visitar(arvore, "")
    return "\n".join(linhas) + "\n"


def doc_no_readme(texto_readme, tabela):
    if INICIO not in texto_readme or FIM not in texto_readme:
        raise ValueError(f"README without the markers {INICIO} / {FIM}")
    antes, resto = texto_readme.split(INICIO, 1)
    _, depois = resto.split(FIM, 1)
    return f"{antes}{INICIO}\n{tabela}{FIM}{depois}"


# ── fzf pickers (run in a large popup opened by the menu) ─────────────────────
ICONE = {"working": ("◐", "yellow"), "blocked": ("▲", "red"), "done": ("✓", "green"), "idle": ("○", "dim")}


def icone(status):
    i, c = ICONE.get(status or "", ("·", "dim"))
    return rgb(c, i)


def pick(tipo):
    ctx = Ctx.carregar()
    prev = hlib.preview_pane_cmd()
    if tipo == "workspace":
        linhas = []
        for w in sorted(api("workspace.list")["workspaces"], key=lambda w: w["number"]):
            foco = api("layout.export", {"tab_id": w["active_tab_id"]})["layout"]["focused_pane_id"]
            atual = rgb("mauve", " ← current") if w["workspace_id"] == ctx["workspace"] else ""
            nome = clean(w.get("label") or w["workspace_id"])
            numero = str(w["number"]).rjust(2)
            tabs = f"{w.get('tab_count', '?')} tabs"
            linhas.append(f"{foco}\t{icone(w.get('agent_status'))} {rgb('accent', numero, True)}  "
                          f"{rgb('text', nome, True)}  {rgb('dim', tabs)}{atual}"
                          f"\t {nome} \t{w['workspace_id']}")
        r = hlib.fzf(linhas, label="workspace", footer="enter go to workspace · esc close", preview=prev)
        if r:
            hlib.apos_sair({"api": "workspace.focus", "params": {"workspace_id": r[1].split("\t")[3]}})
    elif tipo == "tab":
        linhas = []
        for t in _tabs(ctx):
            foco = api("layout.export", {"tab_id": t["tab_id"]})["layout"]["focused_pane_id"]
            atual = rgb("mauve", " ← current") if t["tab_id"] == ctx["tab"] else ""
            nome = clean(t.get("label") or t["tab_id"])
            linhas.append(f"{foco}\t{icone(t.get('agent_status'))} {rgb('accent', str(t['number']).rjust(2), True)}  "
                          f"{rgb('text', nome, True)}  {rgb('dim', str(t['pane_count']) + ' panes')}{atual}"
                          f"\t {nome} \t{t['tab_id']}")
        r = hlib.fzf(linhas, label=f"tab · {clean(ctx['workspace_label'])}", footer="enter go to tab · esc close",
                     preview=prev)
        if r:
            hlib.apos_sair({"api": "tab.focus", "params": {"tab_id": r[1].split("\t")[3]}})
    elif tipo == "agent":
        wss = {w["workspace_id"]: clean(w.get("label")) for w in api("workspace.list")["workspaces"]}
        tabs = {t["tab_id"]: clean(t.get("label")) for t in api("tab.list", {})["tabs"]}
        ordem = {"blocked": 0, "done": 1, "working": 2, "idle": 3}
        linhas = []
        for a in sorted(api("agent.list")["agents"], key=lambda a: ordem.get(a.get("agent_status"), 9)):
            onde = f"{wss.get(a.get('workspace_id'), '')} › {tabs.get(a.get('tab_id'), '')}"
            linhas.append(f"{a['pane_id']}\t{icone(a.get('agent_status'))}  {rgb('accent', onde)}  "
                          f"{rgb('dim', clean(a.get('agent')) + ' · ' + clean(a.get('terminal_title_stripped'))[:60])}"
                          f"\t {onde} ")
        r = hlib.fzf(linhas, label="agents", footer="enter go to agent · blocked and done first · esc close",
                     preview=prev)
        if r:
            hlib.apos_sair({"api": "agent.focus", "params": {"target": r[1].split("\t")[0]}})
    elif tipo in WORKTREE:
        wts = worktrees(ctx, tipo)
        linhas = [f"{w.get('path')}\t{rgb('accent', clean(w.get('branch') or '(detached)'))}  {rgb('dim', clean(w.get('path')))}"
                  f"\t {clean(w.get('branch'))} " for w in wts]
        acao = "open" if tipo == "worktree-open" else "remove"
        r = hlib.fzf(linhas, label=f"{acao} worktree", footer=f"enter {acao} · esc close")
        if not r:
            return
        caminho = r[1].split("\t")[0]
        if tipo == "worktree-open":
            hlib.apos_sair({"argv": [hlib.HERDR, "worktree", "open", "--workspace", ctx["workspace"],
                                     "--path", caminho, "--focus"]})
            return
        ws = next(w["open_workspace_id"] for w in wts if w.get("path") == caminho)
        if input(f"remove worktree {clean(caminho)}? [y/N] ").strip().lower() in ("y", "yes"):
            hlib.cli("worktree", "remove", "--workspace", ws, timeout=60)


# ── main ──────────────────────────────────────────────────────────────────────
def main(argv):
    acao = argv[0] if argv else "menu"
    if acao == "menu":
        menu()
        return 0
    if acao == "pick" and len(argv) > 1:
        try:
            pick(argv[1])
        except (HerdrError, KeyError) as e:
            print(f"error: {clean(str(e) or type(e).__name__)}")
            input("enter to close ")
        return 0
    if acao == "check":
        try:
            erros, avisos = check(carregar_toml(ARVORE), bindings(), acoes_plugin())
        except (OSError, tomllib.TOMLDecodeError) as e:
            erros, avisos = [f"{ARVORE}: {e}"], []
        if "--json" in argv:
            print(json.dumps({"errors": erros, "warnings": avisos}, ensure_ascii=False, indent=2))
        else:
            for a in avisos:
                print(f"warning: {a}")
            for e in erros:
                print(f"error: {e}")
            if not erros:
                print(f"ok: {ARVORE}")
        if erros and "--notify" in argv:
            hlib.notificar("which-key: error in whichkey.toml", f"{erros[0]} (+{len(erros) - 1})" if len(erros) > 1 else erros[0])
        return 1 if erros else 0
    if acao == "doc":
        tabela = doc(carregar_toml(ARVORE))
        if "--write" in argv or "--check" in argv:
            with open(README, encoding="utf-8") as f:
                atual = f.read()
            novo = doc_no_readme(atual, tabela)
            if "--check" in argv:
                if novo != atual:
                    print(f"out of date: run whichkey.py doc --write ({README})")
                    return 1
                print("README up to date")
                return 0
            with open(README, "w", encoding="utf-8") as f:
                f.write(novo)
            print(f"table written to {README}")
            return 0
        sys.stdout.write(tabela)
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
