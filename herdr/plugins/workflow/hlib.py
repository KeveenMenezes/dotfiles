"""Base comum dos scripts Python do plugin keveen.workflow (whichkey.py, bring.py).

Só biblioteca padrão. Os scripts rodam com `/opt/homebrew/bin/python3 -I -S` (isolado: ignora
PYTHON*, site e a pasta atual), então cada um põe a própria pasta no sys.path antes de importar este.

    api(método, params)          socket do herdr (~0,1 ms; a CLI custa ~5 ms por processo)
    cli(*args)                   CLI do herdr, só para o que não tem método no socket
    clean(texto)                 tira caracteres de controle de textos vindos de fora (títulos, rótulos)
    fzf(linhas, ...)             fzf com o visual do tema
    apos_sair(spec)              roda spec depois que o processo atual sair (popup só abre com o
                                 anterior fechado: o herdr responde ui_busy)
"""
import json
import os
import socket
import sys
import time

DIR = os.path.dirname(os.path.realpath(__file__))
HERDR = os.environ.get("HERDR_BIN_PATH") or "/opt/homebrew/bin/herdr"
SOCK = os.environ.get("HERDR_SOCKET_PATH") or os.path.expanduser("~/.config/herdr/herdr.sock")
PLUGIN = "keveen.workflow"
FZF = "/opt/homebrew/bin/fzf"
PY = [sys.executable, "-I", "-S"]
PATH = f"/opt/homebrew/bin:{os.path.expanduser('~/.local/bin')}:/usr/bin:/bin:/usr/sbin:/sbin"

# paleta Prometheus (mesmos tokens do [theme.custom] do config.toml)
COR = {"accent": "#29b8db", "text": "#b6b6b6", "dim": "#6b6b6b", "mauve": "#a579c3",
       "green": "#98c379", "yellow": "#ffc066", "red": "#f44747", "peach": "#ff7d4d",
       "sel": "#153239", "overlay": "#333333"}
R = "\x1b[0m"


def fg(nome, bold=False):
    h = COR.get(nome, nome)
    return f"\x1b[{'1;' if bold else ''}38;2;{int(h[1:3], 16)};{int(h[3:5], 16)};{int(h[5:7], 16)}m"


def rgb(nome, txt, bold=False):
    return f"{fg(nome, bold)}{txt}{R}"


# C0, DEL e C1 viram espaço (tab e quebra de linha também: separam campos do fzf e do painel)
_CONTROLE = {c: " " for c in [*range(0x00, 0x20), 0x7f, *range(0x80, 0xa0)]}


def clean(txt):
    """Texto seguro para pôr na tela: sem escapes (OSC 52, CSI que apaga linha…) nem tabs."""
    return str(txt if txt is not None else "").translate(_CONTROLE)


class HerdrError(RuntimeError):
    def __init__(self, code, message):
        super().__init__(message or code or "erro do herdr")
        self.code = code


_seq = 0


def api(method, params=None, timeout=2.0):
    global _seq
    _seq += 1
    rid = f"wk-{os.getpid()}-{_seq}"
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(timeout)
        try:
            s.connect(SOCK)
            s.sendall((json.dumps({"id": rid, "method": method, "params": params or {}}) + "\n").encode())
            buf = b""
            while not buf.endswith(b"\n"):
                chunk = s.recv(65536)
                if not chunk:
                    break
                buf += chunk
        except (OSError, socket.timeout) as e:
            raise HerdrError("socket", f"herdr não respondeu ({method}): {e}") from None
    try:
        resp = json.loads(buf)
    except ValueError:
        raise HerdrError("resposta", f"resposta inválida do herdr para {method}") from None
    if resp.get("id") != rid:
        raise HerdrError("resposta", f"resposta trocada do herdr para {method}")
    if "error" in resp:
        err = resp["error"] or {}
        raise HerdrError(err.get("code"), err.get("message"))
    return resp.get("result") or {}


def cli(*args, timeout=10):
    import subprocess
    try:
        out = subprocess.run([HERDR, *args], capture_output=True, text=True, timeout=timeout,
                             stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        raise HerdrError("timeout", f"herdr {args[0]} não respondeu em {timeout}s") from None
    if out.returncode != 0:
        try:
            err = json.loads(out.stderr)["error"]
            raise HerdrError(err.get("code"), err.get("message"))
        except (ValueError, KeyError, TypeError):
            raise HerdrError("cli", out.stderr.strip() or f"herdr {args[0]} falhou") from None
    try:
        return json.loads(out.stdout).get("result", {}) if out.stdout.strip() else {}
    except ValueError:
        return {}  # comando que deu certo mas não imprime JSON


def notificar(titulo, corpo=""):
    try:
        api("notification.show", {"title": titulo, "body": corpo or None, "sound": "none"})
    except HerdrError:
        pass


def fzf_cores():
    return ",".join([
        f"fg:{COR['text']}", "bg:-1", f"hl:{COR['accent']}:bold", f"fg+:{COR['text']}:bold", f"bg+:{COR['sel']}",
        f"hl+:{COR['accent']}:bold", f"border:{COR['overlay']}", f"label:{COR['accent']}:bold",
        f"prompt:{COR['accent']}", f"pointer:{COR['accent']}", f"marker:{COR['green']}", f"info:{COR['dim']}",
        f"header:{COR['dim']}", f"footer:{COR['dim']}", f"spinner:{COR['mauve']}", f"query:{COR['text']}",
        "gutter:-1", f"preview-border:{COR['overlay']}", f"preview-label:{COR['mauve']}:bold",
        f"input-border:{COR['accent']}", f"list-border:{COR['overlay']}",
    ])


def preview_pane_cmd():
    """Comando de preview do fzf: tela visível da pane do campo 1, sem as linhas vazias do fim.
    Sem Python no meio (roda a cada movimento do cursor)."""
    import shlex
    return (f"{shlex.quote(HERDR)} pane read {{1}} --source visible --format ansi 2>&1 | "
            "awk '{a[NR]=$0} NF{l=NR} END{for(i=1;i<=l;i++)print a[i]}'")


def fzf(linhas, *, label="", footer="", preview=None, expect=(), with_nth="2", extra=()):
    """Devolve (tecla, linha escolhida) ou None se cancelou. Campos separados por tab; o 1º é a chave."""
    import subprocess
    cmd = [FZF, "--ansi", "--style=full", "--layout=reverse", "--height=100%", "--highlight-line",
           "--gutter= ", "--delimiter=\t", f"--with-nth={with_nth}", "--prompt=› ", "--pointer=▌",
           f"--input-label= {label} ", "--info=inline-right", f"--color={fzf_cores()}", "--footer-border=none",
           *extra]
    if footer:
        cmd.append(f"--footer={footer}")
    if preview:
        cmd += [f"--preview={preview}", "--preview-window=down,55%,follow,nowrap,border-top",
                "--bind=focus:transform-preview-label:echo {3}"]
    if expect:
        cmd.append("--expect=" + ",".join(expect))
    r = subprocess.run(cmd, input="\n".join(linhas), stdout=subprocess.PIPE, text=True)
    if r.returncode != 0 or not r.stdout.strip():
        return None
    partes = r.stdout.split("\n")
    if expect:
        return partes[0], (partes[1] if len(partes) > 1 else "")
    return "", partes[0]


# ── depois que este processo sair ─────────────────────────────────────────────
# Só um popup por vez: o herdr responde ui_busy enquanto o anterior não fecha. Ações que abrem outro
# popup ou mudam o foco rodam depois que o menu sai (apos_sair). Com ui.popup_follows_focus (build
# local do herdr) um popup aberto acompanha a tab em foco, então não fica órfão escondido.
def apos_sair(spec, env=None):
    """Agenda spec para depois que o processo atual sair. spec:
    {"api": método, "params": {...}}, {"argv": [...], "cwd": dir} ou {"seq": [spec, ...]}.
    Repete só em ui_busy (popup anterior ainda fechando); outro erro vira notificação."""
    import subprocess
    subprocess.Popen([*PY, os.path.join(DIR, "hlib.py"), "apos-sair", str(os.getpid()), json.dumps(spec)],
                     env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def vivo(pid):
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def _passo(spec, limite):
    """Roda um passo; True se deu certo (ou falhou de vez, já avisado), False se segue ui_busy."""
    import subprocess
    while True:
        try:
            if "api" in spec:
                api(spec["api"], spec.get("params"))
                return True
            r = subprocess.run(spec["argv"], cwd=spec.get("cwd"), capture_output=True, text=True, timeout=60,
                               stdin=subprocess.DEVNULL)
            if r.returncode == 0:
                return True
            if "ui_busy" not in r.stderr and "ui_busy" not in r.stdout:
                ultima = ((r.stderr or r.stdout).strip().splitlines() or ["?"])[-1]
                notificar("herdr: ação falhou", clean(ultima)[:200])
                return True
        except HerdrError as e:
            if e.code != "ui_busy":
                notificar("herdr: ação falhou", clean(str(e))[:200])
                return True
        except Exception as e:  # noqa: BLE001 — processo destacado: só resta avisar
            notificar("herdr: ação falhou", clean(str(e) or type(e).__name__)[:200])
            return True
        if time.monotonic() > limite:
            notificar("herdr: popup ocupado", "outro popup continuou aberto; tente de novo")
            return False
        time.sleep(0.01)


def _rodar_apos_sair(pid, spec):
    limite = time.monotonic() + 3
    while vivo(pid) and time.monotonic() < limite:  # espera o popup sair
        time.sleep(0.005)
    for passo in spec.get("seq", [spec]):
        if not _passo(passo, time.monotonic() + 1.5):
            return


if __name__ == "__main__" and len(sys.argv) == 4 and sys.argv[1] == "apos-sair":
    _rodar_apos_sair(int(sys.argv[2]), json.loads(sys.argv[3]))
