"""Finder for panes across all workspaces, with a live preview, to bring one into the current tab.

    bring.py open    opens the popup (plugin action; target pane = the focused one)
    bring.py menu    the finder (runs inside the popup; target in BRING_TARGET)

In the finder: enter brings it to the right of the focused pane, ctrl-j brings it below, ctrl-o just goes to it.
Bringing the last pane of a workspace closes that workspace, so it asks for confirmation.
Runs with /opt/homebrew/bin/python3 -I -S (see hlib.py).
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import hlib  # noqa: E402
from hlib import HerdrError, api, clean, rgb  # noqa: E402

ESTADO = {"working": ("◐", "yellow"), "blocked": ("▲", "red"), "done": ("✓", "green"),
          "idle": ("○", "dim"), "unknown": ("?", "dim")}
LUGAR = 58  # width of the "workspace › tab · pane" column


def largura(txt, n):
    txt = clean(txt)
    return txt[: n - 1] + "…" if len(txt) > n else txt.ljust(n)


def linhas(alvo):
    wss = {w["workspace_id"]: w for w in api("workspace.list")["workspaces"]}
    tabs = {t["tab_id"]: t for t in api("tab.list", {})["tabs"]}
    panes = api("pane.list", {})["panes"]
    meu = next((p for p in panes if p["pane_id"] == alvo), None)
    if meu is None:
        raise HerdrError("pane", f"pane {alvo} no longer exists")
    por_ws = {}
    for p in panes:
        por_ws[p["workspace_id"]] = por_ws.get(p["workspace_id"], 0) + 1

    def ordem(p):  # current workspace first, then in sidebar order
        return (p["workspace_id"] != meu["workspace_id"], wss.get(p["workspace_id"], {}).get("number", 99),
                tabs.get(p["tab_id"], {}).get("number", 99), p["pane_id"])

    out = []
    for p in sorted(panes, key=ordem):
        if p["tab_id"] == meu["tab_id"]:
            continue
        ws, tab = wss.get(p["workspace_id"], {}), tabs.get(p["tab_id"], {})
        if p.get("agent"):
            icone, cor = ESTADO.get(p.get("agent_status") or "unknown", ESTADO["unknown"])
            quem = clean(p["agent"])
        else:
            icone, cor, quem = "›", "dim", "shell"
        tab_label = clean(tab.get("label"))
        nome = clean(p.get("label")) or tab_label or quem
        titulo = clean(p.get("terminal_title_stripped")) or os.path.basename(p.get("foreground_cwd") or p.get("cwd") or "")
        fecha = por_ws.get(p["workspace_id"], 0) == 1
        cor_ws = "mauve" if p["workspace_id"] == meu["workspace_id"] else "accent"
        ws_label = clean(ws.get("label")) or p["workspace_id"]
        # workspace › tab · pane (the pane only shows when its name differs from the tab's)
        partes = [(ws_label, cor_ws, False), (" › ", "dim", False), (tab_label, "text", True)]
        if nome != tab_label:
            partes += [(" · ", "dim", False), (nome, "text", False)]
        cru = "".join(t for t, _, _ in partes)
        if len(cru) > LUGAR:  # shortens the workspace, the longest piece
            partes[0] = (ws_label[: max(8, len(ws_label) - (len(cru) - LUGAR)) - 1] + "…", cor_ws, False)
            cru = "".join(t for t, _, _ in partes)
        lugar = "".join(rgb(c, t, b) for t, c, b in partes) + " " * max(0, LUGAR - len(cru))
        visivel = "  ".join([
            rgb(cor, icone), lugar, rgb("dim", largura(quem, 6)),
            rgb("dim", largura(titulo, 70).rstrip()) + (rgb("peach", "  ⚠ closes the workspace") if fecha else ""),
        ])
        rotulo = f" {ws_label} › {tab_label}" + (f" · {nome} " if nome != tab_label else " ")
        out.append("\t".join([p["pane_id"], "1" if fecha else "0", rotulo, visivel, ws_label]))
    return out


def abrir():
    ctx = json.loads(os.environ.get("HERDR_PLUGIN_CONTEXT_JSON") or "{}")
    alvo = ctx.get("focused_pane_id") or os.environ.get("HERDR_PANE_ID", "")
    if not alvo:
        raise SystemExit("bring: don't know which pane is focused")
    api("plugin.pane.open", {"plugin_id": hlib.PLUGIN, "entrypoint": "bring", "focus": True,
                             "env": {"BRING_TARGET": alvo}})


def menu(alvo):
    entradas = linhas(alvo)
    if not entradas:
        print("no panes in other tabs")
        input("enter to close ")
        return
    r = hlib.fzf(entradas, label="bring to this tab", with_nth="4", expect=("ctrl-j", "ctrl-o"),
                 footer="enter bring right · ctrl-j bring below · ctrl-o go to it · esc close",
                 preview=hlib.preview_pane_cmd(),
                 extra=["--nth=1,..", "--tiebreak=begin,index", "--list-label= panes "])
    if not r:
        return
    tecla, escolha = r
    pane, fecha, _, _, ws_label = escolha.split("\t")[:5]
    if tecla == "ctrl-o":  # may be in another workspace: only after the popup closes
        hlib.apos_sair({"api": "pane.focus", "params": {"pane_id": pane}})
        return
    if fecha == "1":
        resp = input(f"\n  {rgb('peach', '⚠')} it's the last pane of '{ws_label}': bringing it closes that workspace. "
                     f"Continue? [s/N] ").strip().lower()
        if resp not in ("s", "sim", "y"):
            return
    tab = api("pane.get", {"pane_id": alvo})["pane"]["tab_id"]
    api("pane.move", {"pane_id": pane, "focus": True,
                      "destination": {"type": "tab", "tab_id": tab, "target_pane_id": alvo,
                                      "split": "down" if tecla == "ctrl-j" else "right"}})


if __name__ == "__main__":
    acao = sys.argv[1] if len(sys.argv) > 1 else "menu"
    try:
        if acao == "open":
            abrir()
        elif acao == "menu":
            alvo = os.environ.get("BRING_TARGET", "")
            if not alvo:
                raise SystemExit("bring: BRING_TARGET is missing")
            menu(alvo)
        else:
            raise SystemExit(__doc__)
    except HerdrError as e:
        if acao == "menu":
            print(f"error: {clean(str(e))}")
            input("enter to close ")
        sys.exit(f"bring: {e}")
