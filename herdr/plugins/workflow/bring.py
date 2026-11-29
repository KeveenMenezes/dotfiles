"""Buscador de panes de todos os workspaces, com preview ao vivo, para trazer para a tab atual.

    bring.py open    abre o popup (ação do plugin; pane alvo = a focada)
    bring.py menu    o buscador (roda dentro do popup; alvo em BRING_TARGET)

No buscador: enter traz à direita da pane focada, ctrl-j traz embaixo, ctrl-o só vai até ela.
Trazer a última pane de um workspace fecha o workspace, então isso pede confirmação.
Roda com /opt/homebrew/bin/python3 -I -S (ver hlib.py).
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import hlib  # noqa: E402
from hlib import HerdrError, api, clean, rgb  # noqa: E402

ESTADO = {"working": ("◐", "yellow"), "blocked": ("▲", "red"), "done": ("✓", "green"),
          "idle": ("○", "dim"), "unknown": ("?", "dim")}
LUGAR = 58  # largura da coluna "workspace › tab · pane"


def largura(txt, n):
    txt = clean(txt)
    return txt[: n - 1] + "…" if len(txt) > n else txt.ljust(n)


def linhas(alvo):
    wss = {w["workspace_id"]: w for w in api("workspace.list")["workspaces"]}
    tabs = {t["tab_id"]: t for t in api("tab.list", {})["tabs"]}
    panes = api("pane.list", {})["panes"]
    meu = next((p for p in panes if p["pane_id"] == alvo), None)
    if meu is None:
        raise HerdrError("pane", f"pane {alvo} não existe mais")
    por_ws = {}
    for p in panes:
        por_ws[p["workspace_id"]] = por_ws.get(p["workspace_id"], 0) + 1

    def ordem(p):  # workspace atual primeiro, depois pela ordem da barra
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
        # workspace › tab · pane (a pane só aparece quando o nome difere do da tab)
        partes = [(ws_label, cor_ws, False), (" › ", "dim", False), (tab_label, "text", True)]
        if nome != tab_label:
            partes += [(" · ", "dim", False), (nome, "text", False)]
        cru = "".join(t for t, _, _ in partes)
        if len(cru) > LUGAR:  # encurta o workspace, que é o pedaço mais longo
            partes[0] = (ws_label[: max(8, len(ws_label) - (len(cru) - LUGAR)) - 1] + "…", cor_ws, False)
            cru = "".join(t for t, _, _ in partes)
        lugar = "".join(rgb(c, t, b) for t, c, b in partes) + " " * max(0, LUGAR - len(cru))
        visivel = "  ".join([
            rgb(cor, icone), lugar, rgb("dim", largura(quem, 6)),
            rgb("dim", largura(titulo, 70).rstrip()) + (rgb("peach", "  ⚠ fecha o workspace") if fecha else ""),
        ])
        rotulo = f" {ws_label} › {tab_label}" + (f" · {nome} " if nome != tab_label else " ")
        out.append("\t".join([p["pane_id"], "1" if fecha else "0", rotulo, visivel, ws_label]))
    return out


def abrir():
    ctx = json.loads(os.environ.get("HERDR_PLUGIN_CONTEXT_JSON") or "{}")
    alvo = ctx.get("focused_pane_id") or os.environ.get("HERDR_PANE_ID", "")
    if not alvo:
        raise SystemExit("bring: não sei qual é a pane focada")
    api("plugin.pane.open", {"plugin_id": hlib.PLUGIN, "entrypoint": "bring", "focus": True,
                             "env": {"BRING_TARGET": alvo}})


def menu(alvo):
    entradas = linhas(alvo)
    if not entradas:
        print("nenhuma pane em outras tabs")
        input("enter fecha ")
        return
    r = hlib.fzf(entradas, label="trazer para esta tab", with_nth="4", expect=("ctrl-j", "ctrl-o"),
                 footer="enter traz à direita · ctrl-j traz embaixo · ctrl-o vai até ela · esc fecha",
                 preview=hlib.preview_pane_cmd(),
                 extra=["--nth=1,..", "--tiebreak=begin,index", "--list-label= panes "])
    if not r:
        return
    tecla, escolha = r
    pane, fecha, _, _, ws_label = escolha.split("\t")[:5]
    if tecla == "ctrl-o":  # pode ser em outro workspace: só depois que o popup fechar
        hlib.apos_sair({"api": "pane.focus", "params": {"pane_id": pane}})
        return
    if fecha == "1":
        resp = input(f"\n  {rgb('peach', '⚠')} é a última pane de '{ws_label}': trazer fecha esse workspace. "
                     f"Continuar? [s/N] ").strip().lower()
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
                raise SystemExit("bring: falta BRING_TARGET")
            menu(alvo)
        else:
            raise SystemExit(__doc__)
    except HerdrError as e:
        if acao == "menu":
            print(f"erro: {clean(str(e))}")
            input("enter fecha ")
        sys.exit(f"bring: {e}")
