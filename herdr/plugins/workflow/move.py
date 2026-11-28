"""Move a pane focada para uma borda da tab, como o ctrl-w H/J/K/L do Neovim.

    move.py left|down|up|right [pane_id]

left/right: a pane vai para a borda esquerda/direita com a altura inteira da tab;
up/down: para o topo/base com a largura inteira. As outras panes mantêm o arranjo entre si e,
como no equalalways do Neovim, os tamanhos são igualados.
Sem pane_id, usa a pane focada (contexto do plugin, HERDR_PLUGIN_CONTEXT_JSON).

O herdr não tem "mover dentro da tab" (pane move na mesma tab é no-op) e o layout.apply recria os
terminais, então a árvore é lida com layout.export e remontada com pane.move: as outras panes vão
para uma tab temporária e voltam no lugar novo. Processos (agents, servidores) seguem rodando e as
panes mantêm o ID. Se algo falhar no meio, as panes estacionadas voltam para a tab original.
Roda com /opt/homebrew/bin/python3 -I -S (ver hlib.py).
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from hlib import HerdrError, api, notificar  # noqa: E402

LADOS = ("left", "down", "up", "right")


def leaves(n):
    return [n["pane_id"]] if n["type"] == "pane" else leaves(n["first"]) + leaves(n["second"])


def without(n, pid):
    """A árvore sem a pane pid; o irmão ocupa o lugar do split que sobrou."""
    if n["type"] == "pane":
        return None if n["pane_id"] == pid else n
    a, b = without(n["first"], pid), without(n["second"], pid)
    if a is None or b is None:
        return a or b
    return {**n, "first": a, "second": b}


def shape(n):
    if n["type"] == "pane":
        return n["pane_id"]
    return [n["direction"], shape(n["first"]), shape(n["second"])]


def fatias(n, direcao):
    """Quantas panes ficam lado a lado em n na direção dada."""
    if n["type"] == "split" and n["direction"] == direcao:
        return fatias(n["first"], direcao) + fatias(n["second"], direcao)
    return 1


def igualar(n):
    """Tamanhos iguais, como o equalalways do Neovim: cada pane de uma fileira recebe a mesma fatia."""
    if n["type"] == "pane":
        return n
    d = n["direction"]
    ratio = fatias(n["first"], d) / (fatias(n["first"], d) + fatias(n["second"], d))
    return {**n, "ratio": ratio, "first": igualar(n["first"]), "second": igualar(n["second"])}


def nova_arvore(root, pane, lado):
    """Layout com a pane na borda pedida; None se nada muda (sozinha na tab ou já na borda)."""
    resto = without(root, pane)
    if resto is None:
        return None
    p = {"type": "pane", "pane_id": pane}
    direcao = "right" if lado in ("left", "right") else "down"
    primeiro, segundo = (p, resto) if lado in ("left", "up") else (resto, p)
    novo = igualar({"type": "split", "direction": direcao, "ratio": 0.5, "first": primeiro, "second": segundo})
    return None if shape(novo) == shape(root) else novo


def mover(pane, tab, split, alvo, ratio=None):
    dest = {"type": "tab", "tab_id": tab, "split": split, "target_pane_id": alvo}
    if ratio is not None:
        dest["ratio"] = round(ratio, 4)
    return api("pane.move", {"pane_id": pane, "destination": dest, "focus": False})


def build(n, tab, mover=mover):
    """Monta n na tab; a primeira folha de n já está lá ocupando a área toda de n."""
    if n["type"] == "pane":
        return
    anchor, novo = leaves(n["first"])[0], leaves(n["second"])[0]
    mover(novo, tab, n["direction"], anchor, n["ratio"])
    build(n["first"], tab, mover)
    build(n["second"], tab, mover)


def aplicar(lay, pane, novo):
    tab, ws, root = lay["tab_id"], lay["workspace_id"], lay["root"]
    if lay.get("zoomed"):
        api("pane.zoom", {"pane_id": pane, "mode": "off"})
    # estaciona tudo menos a âncora (primeira folha do layout novo), que segura a tab aberta
    anchor = leaves(novo)[0]
    fora = [x for x in leaves(root) if x != anchor]
    r = api("pane.move", {"pane_id": fora[0], "focus": False,
                          "destination": {"type": "new_tab", "workspace_id": ws, "label": "↺"}})
    temp = r["move_result"]["pane"]["tab_id"]
    try:
        for x in fora[1:]:
            mover(x, temp, "down", fora[0])
        build(novo, tab)
    except HerdrError:
        resgatar(fora, temp, tab, anchor)
        raise
    api("pane.focus", {"pane_id": pane})


def resgatar(fora, temp, tab, anchor):
    """Devolve à tab original as panes que ficaram na temporária (rollback)."""
    for x in fora:
        try:
            if api("pane.get", {"pane_id": x})["pane"]["tab_id"] == temp:
                mover(x, tab, "right", anchor)
        except HerdrError:
            pass
    try:
        api("pane.focus", {"pane_id": anchor})
    except HerdrError:
        pass


def main(argv):
    if not argv or argv[0] not in LADOS:
        print(__doc__)
        return 2
    lado = argv[0]
    pane = argv[1] if len(argv) > 1 else ""
    if not pane:
        ctx = json.loads(os.environ.get("HERDR_PLUGIN_CONTEXT_JSON") or "{}")
        pane = ctx.get("focused_pane_id") or ""
    if not pane:
        print("move: não sei qual é a pane focada", file=sys.stderr)
        return 1
    try:
        lay = api("layout.export", {"pane_id": pane})["layout"]
        novo = nova_arvore(lay["root"], pane, lado)
        if novo:
            aplicar(lay, pane, novo)
    except HerdrError as e:
        notificar("mover pane falhou", str(e))
        print(f"move: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
