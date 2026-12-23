"""Shared base for the Python scripts of the keveen.workflow plugin (whichkey.py, bring.py).

Standard library only. The scripts run with `/opt/homebrew/bin/python3 -I -S` (isolated: ignores
PYTHON*, site and the current folder), so each one puts its own folder on sys.path before importing this.

    api(method, params)          herdr socket (~0.1 ms; the CLI costs ~5 ms per process)
    cli(*args)                   herdr CLI, only for what has no socket method
    clean(text)                  strips control characters from outside text (titles, labels)
    fzf(lines, ...)              fzf with the theme's look
    apos_sair(spec)              runs spec after the current process exits (a popup only opens once
                                 the previous one has closed: herdr answers ui_busy)
"""
import json
import os
import re
import socket
import sys
import time
import unicodedata

DIR = os.path.dirname(os.path.realpath(__file__))
HERDR = os.environ.get("HERDR_BIN_PATH") or "/opt/homebrew/bin/herdr"
SOCK = os.environ.get("HERDR_SOCKET_PATH") or os.path.expanduser("~/.config/herdr/herdr.sock")
PLUGIN = "keveen.workflow"
FZF = "/opt/homebrew/bin/fzf"
PY = [sys.executable, "-I", "-S"]
PATH = f"/opt/homebrew/bin:{os.path.expanduser('~/.local/bin')}:/usr/bin:/bin:/usr/sbin:/sbin"

# Prometheus palette (same tokens as [theme.custom] in config.toml)
COR = {"accent": "#29b8db", "text": "#b6b6b6", "dim": "#6b6b6b", "mauve": "#a579c3",
       "green": "#98c379", "yellow": "#ffc066", "red": "#f44747", "peach": "#ff7d4d",
       "sel": "#153239", "overlay": "#333333"}
R = "\x1b[0m"


def fg(nome, bold=False):
    h = COR.get(nome, nome)
    return f"\x1b[{'1;' if bold else ''}38;2;{int(h[1:3], 16)};{int(h[3:5], 16)};{int(h[5:7], 16)}m"


def rgb(nome, txt, bold=False):
    return f"{fg(nome, bold)}{txt}{R}"


# C0, DEL and C1 become a space (tab and newline too: they separate fzf and panel fields)
_CONTROLE = {c: " " for c in [*range(0x00, 0x20), 0x7f, *range(0x80, 0xa0)]}


def clean(txt):
    """Text that is safe to put on screen: no escapes (OSC 52, CSI that erases a line…) and no tabs."""
    return str(txt if txt is not None else "").translate(_CONTROLE)


# escape sequences that take no column: CSI (colors, erase), ESC 7/8 (save/restore cursor), OSC
_ESCAPE = re.compile(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|[78]|\][^\x07\x1b]*(?:\x07|\x1b\\))")


def sem_cor(txt):
    """The text without escape sequences (what a command printed with colors)."""
    return _ESCAPE.sub("", txt)


def _colunas(ch):
    if unicodedata.combining(ch):
        return 0
    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1


def largura(txt):
    """Columns the text takes on screen (escape sequences take none)."""
    return sum(_colunas(ch) for ch in _ESCAPE.sub("", txt))


def cortar(txt, colunas):
    """The text in at most `colunas` columns, ending in "…" when cut. Escape sequences all stay (a color
    reset or a saved cursor after the cut still applies); only visible characters past the limit go."""
    if largura(txt) <= colunas:
        return txt
    out, usadas, cortado, i = [], 0, False, 0
    while i < len(txt):
        m = _ESCAPE.match(txt, i)
        if m:
            out.append(m.group())
            i = m.end()
            continue
        ch = txt[i]
        i += 1
        if cortado:
            continue
        w = _colunas(ch)
        if usadas + w > colunas - 1:
            out.append("…")
            cortado = True
            continue
        out.append(ch)
        usadas += w
    return "".join(out)


class HerdrError(RuntimeError):
    def __init__(self, code, message):
        super().__init__(message or code or "herdr error")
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
            raise HerdrError("socket", f"herdr did not respond ({method}): {e}") from None
    try:
        resp = json.loads(buf)
    except ValueError:
        raise HerdrError("response", f"invalid herdr response to {method}") from None
    if resp.get("id") != rid:
        raise HerdrError("response", f"mismatched herdr response to {method}")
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
        raise HerdrError("timeout", f"herdr {args[0]} did not respond within {timeout}s") from None
    if out.returncode != 0:
        try:
            err = json.loads(out.stderr)["error"]
            raise HerdrError(err.get("code"), err.get("message"))
        except (ValueError, KeyError, TypeError):
            raise HerdrError("cli", out.stderr.strip() or f"herdr {args[0]} failed") from None
    try:
        return json.loads(out.stdout).get("result", {}) if out.stdout.strip() else {}
    except ValueError:
        return {}  # command that succeeded but prints no JSON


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
    """fzf preview command: visible screen of the pane in field 1, without the trailing empty lines.
    No Python in between (it runs on every cursor move)."""
    import shlex
    return (f"{shlex.quote(HERDR)} pane read {{1}} --source visible --format ansi 2>&1 | "
            "awk '{a[NR]=$0} NF{l=NR} END{for(i=1;i<=l;i++)print a[i]}'")


def fzf(linhas, *, label="", footer="", preview=None, expect=(), with_nth="2", extra=()):
    """Returns (key, chosen line), or None if cancelled. Fields separated by tab; the 1st is the key."""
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


# ── after this process exits ──────────────────────────────────────────────────
# Only one popup at a time: herdr answers ui_busy until the previous one closes. Actions that open another
# popup or change focus run after the menu exits (apos_sair). With ui.popup_follows_focus (local herdr
# build) an open popup follows the focused tab, so it is not left orphaned and hidden.
def apos_sair(spec, env=None):
    """Schedules spec for after the current process exits. spec:
    {"api": method, "params": {...}}, {"argv": [...], "cwd": dir} or {"seq": [spec, ...]}.
    Retries only on ui_busy (previous popup still closing); any other error becomes a notification."""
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
    """Runs one step; True if it worked (or failed for good, already reported), False if still ui_busy."""
    import subprocess
    espera = 0.01  # ui_busy: retries at 10, 20, 40, 80, 100, 100… ms (a closing popup takes tens of ms)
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
                notificar("herdr: action failed", clean(ultima)[:200])
                return True
        except HerdrError as e:
            if e.code != "ui_busy":
                notificar("herdr: action failed", clean(str(e))[:200])
                return True
        except Exception as e:  # noqa: BLE001 — detached process: all that is left is to notify
            notificar("herdr: action failed", clean(str(e) or type(e).__name__)[:200])
            return True
        if time.monotonic() > limite:
            notificar("herdr: popup busy", "another popup stayed open; try again")
            return False
        time.sleep(espera)
        espera = min(espera * 2, 0.1)


def esperar_sair(pid, segundos):
    """Waits for the process to exit (at most `segundos`): kqueue NOTE_EXIT, no polling; polls where it is missing."""
    import select
    if hasattr(select, "kqueue"):
        kq = select.kqueue()
        try:
            ev = select.kevent(pid, filter=select.KQ_FILTER_PROC, flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                               fflags=select.KQ_NOTE_EXIT)
            kq.control([ev], 1, segundos)
            return
        except OSError:
            return  # already gone (ESRCH)
        finally:
            kq.close()
    limite = time.monotonic() + segundos
    while vivo(pid) and time.monotonic() < limite:
        time.sleep(0.005)


def _rodar_apos_sair(pid, spec):
    esperar_sair(pid, 3)  # the popup has to be gone before a focus change (see apos_sair)
    for passo in spec.get("seq", [spec]):
        if not _passo(passo, time.monotonic() + 1.5):
            return


if __name__ == "__main__" and len(sys.argv) == 4 and sys.argv[1] == "apos-sair":
    _rodar_apos_sair(int(sys.argv[2]), json.loads(sys.argv[3]))
