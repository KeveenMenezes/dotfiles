#!/usr/bin/env python3
"""onvue-timesheet: builds the monthly OnVue timesheet from Azure Boards + Outlook.

Every heavy step lives here so the agent only moves data between tools:
  days         business days of the month (BR national holidays + OnVue's own list)
  should-run   exit 0 when today is the trigger day (or later) and the month is not done
  azure        Azure Boards work items of the month -> state/azure.json
  meetings     Outlook search results (tool-result files or TSV) -> state/meetings.json
  onvue-state  week totals/holidays read from OnVue -> state/onvue.json
  plan         builds state/plan.json + plan.md and prints the summary
  js           prints the JS to run in the OnVue tab (verify | submit)
  check        compares OnVue totals with the plan; marks the month done when they match
  done         marks the month as done by hand
State lives in ~/.local/share/onvue-timesheet/<YYYY-MM>/.
"""
import argparse, datetime as dt, json, os, re, subprocess, sys
from collections import defaultdict
from pathlib import Path

SKILL = Path(__file__).resolve().parent.parent
CFG = json.loads((SKILL / "config.json").read_text())
STATE_ROOT = Path(os.environ.get("ONVUE_STATE", "~/.local/share/onvue-timesheet")).expanduser()
WD = ["Seg", "Ter", "Qua", "Qui", "Sex", "Sáb", "Dom"]


# ---------------------------------------------------------------- calendar
def easter(y):
    a, b, c = y % 19, y // 100, y % 100
    d, e = b // 4, b % 4
    f = (b + 8) // 25
    g = (b - f + 1) // 3
    h = (19 * a + b - d - g + 15) % 30
    i, k = c // 4, c % 4
    l = (32 + 2 * e + 2 * i - h - k) % 7
    m = (a + 11 * h + 22 * l) // 451
    mo = (h + l - 7 * m + 114) // 31
    return dt.date(y, mo, (h + l - 7 * m + 114) % 31 + 1)


def holidays(year, month_dir=None):
    """BR national holidays, the same set OnVue uses (no Carnaval), plus config extras
    and whatever OnVue itself flagged for the month (onvue.json)."""
    e = easter(year)
    hs = {dt.date(year, m, d): n for m, d, n in [
        (1, 1, "Confraternização"), (4, 21, "Tiradentes"), (5, 1, "Dia do Trabalho"),
        (9, 7, "Independência"), (10, 12, "Nossa Senhora Aparecida"), (11, 2, "Finados"),
        (11, 15, "Proclamação da República"), (11, 20, "Consciência Negra"), (12, 25, "Natal")]}
    hs[e - dt.timedelta(days=2)] = "Sexta-feira Santa"
    hs[e + dt.timedelta(days=60)] = "Corpus Christi"
    for s in CFG.get("extra_holidays", []):
        hs[dt.date.fromisoformat(s)] = "Feriado (config)"
    if month_dir and (month_dir / "onvue.json").exists():
        for d, v in json.loads((month_dir / "onvue.json").read_text()).items():
            if v.get("holiday"):
                hs[dt.date.fromisoformat(d)] = v["holiday"]
    return hs


def month_bounds(m):
    y, mo = map(int, m.split("-"))
    first = dt.date(y, mo, 1)
    nxt = dt.date(y + (mo == 12), mo % 12 + 1, 1)
    return first, nxt - dt.timedelta(days=1)


def business_days(m, month_dir=None):
    first, last = month_bounds(m)
    hs = holidays(first.year, month_dir)
    out, d = [], first
    while d <= last:
        if d.weekday() < 5 and d not in hs:
            out.append(d)
        d += dt.timedelta(days=1)
    return out


def trigger_day(m):
    bd = business_days(m)
    n = CFG["trigger"]["business_days_before_last"]
    return bd[max(0, len(bd) - 1 - n)]


def mdir(m):
    p = STATE_ROOT / m
    p.mkdir(parents=True, exist_ok=True)
    return p


def cur_month():
    return dt.date.today().strftime("%Y-%m")


def hm(minutes):
    return f"{minutes // 60}:{minutes % 60:02d}"


def rule_for(rules, text):
    for r in rules:
        if re.search(r["match"], text or ""):
            return r
    return rules[-1]


# ---------------------------------------------------------------- azure
def cmd_azure(a):
    first, last = month_bounds(a.month)
    since = first - dt.timedelta(days=CFG["azure"]["lookback_days"])
    az = CFG["azure"]
    fields = ("[System.Id],[System.Title],[System.State],[System.WorkItemType],[System.CreatedDate],"
              "[System.CreatedBy],[System.ChangedDate],[Microsoft.VSTS.Common.ActivatedDate],"
              "[Microsoft.VSTS.Common.ClosedDate],[System.Parent]")
    wiql = (f"SELECT {fields} FROM WorkItems WHERE [System.AssignedTo] = @Me "
            f"AND [System.ChangedDate] >= '{since}' AND [System.CreatedDate] < '{last + dt.timedelta(days=1)}'")

    def q(w):
        r = subprocess.run(["az", "boards", "query", "--org", az["org"], "--project", az["project"],
                            "--wiql", w, "-o", "json"], capture_output=True, text=True)
        if r.returncode != 0 or not r.stdout.strip():
            sys.exit(f"az boards query failed: {r.stderr.strip()[:400]}\n(run `az login` and retry)")
        return json.loads(r.stdout)

    items = q(wiql)
    me = subprocess.run(["az", "account", "show", "--query", "user.name", "-o", "tsv"],
                        capture_output=True, text=True).stdout.strip().lower()
    parents = sorted({w["fields"].get("System.Parent") for w in items if w["fields"].get("System.Parent")})
    ptitle = {}
    for i in range(0, len(parents), 150):
        ids = ",".join(map(str, parents[i:i + 150]))
        for w in q(f"SELECT [System.Id],[System.Title] FROM WorkItems WHERE [System.Id] IN ({ids})"):
            ptitle[w["id"]] = w["fields"].get("System.Title", "")
    g = lambda f, k: (f.get(k) or "")[:10] or None
    out = []
    for w in items:
        f = w["fields"]
        cb = f.get("System.CreatedBy") or {}
        out.append(dict(
            id=w["id"], type=f.get("System.WorkItemType"), state=f.get("System.State"),
            title=f.get("System.Title", ""), parent=f.get("System.Parent"),
            parent_title=ptitle.get(f.get("System.Parent"), ""),
            created=g(f, "System.CreatedDate"), changed=g(f, "System.ChangedDate"),
            activated=g(f, "Microsoft.VSTS.Common.ActivatedDate"), closed=g(f, "Microsoft.VSTS.Common.ClosedDate"),
            created_by_me=(cb.get("uniqueName", "") if isinstance(cb, dict) else str(cb)).lower() == me))
    (mdir(a.month) / "azure.json").write_text(json.dumps(out, ensure_ascii=False))
    print(f"azure: {len(out)} work items ({sum(1 for x in out if x['type'] != 'User Story')} tasks) -> {mdir(a.month) / 'azure.json'}")


# ---------------------------------------------------------------- meetings
def _events_from_obj(o, acc):
    if isinstance(o, list):
        for x in o:
            _events_from_obj(x, acc)
    elif isinstance(o, dict):
        if "subject" in o and "start" in o:
            acc.append(o)
        elif "text" in o and isinstance(o["text"], str):
            for line in o["text"].splitlines() or [o["text"]]:
                try:
                    _events_from_obj(json.loads(line), acc)
                except ValueError:
                    pass


def cmd_meetings(a):
    md = mdir(a.month)
    path = md / "meetings.json"
    ev = {} if a.reset or not path.exists() else {k: v for k, v in
                                                   ((e["key"], e) for e in json.loads(path.read_text()))}
    raw = []
    for f in a.files or []:
        txt = Path(f).expanduser().read_text()
        try:
            _events_from_obj(json.loads(txt), raw)
        except ValueError:
            for line in txt.splitlines():
                try:
                    _events_from_obj(json.loads(line), raw)
                except ValueError:
                    pass
    for e in raw:
        if e.get("isAllDay"):
            continue
        s, en = e["start"]["dateTime"][:16], e["end"]["dateTime"][:16]
        cancelled = bool(e.get("isCancelled")) or e.get("showAs") == "free"
        k = f"{s}|{en}|{e['subject'].strip()}"
        ev[k] = dict(key=k, start=s, end=en, subject=e["subject"].strip(), cancelled=cancelled)
    if a.tsv:  # start<TAB>end<TAB>cancelled(0/1)<TAB>subject ; '-' reads stdin
        src = sys.stdin.read() if a.tsv == "-" else Path(a.tsv).read_text()
        for line in src.splitlines():
            p = line.split("\t")
            if len(p) >= 4:
                s, en = p[0].strip()[:16].replace(" ", "T"), p[1].strip()[:16].replace(" ", "T")
                if len(en) == 5:
                    en = s[:11] + en
                k = f"{s}|{en}|{p[3].strip()}"
                ev[k] = dict(key=k, start=s, end=en, subject=p[3].strip(), cancelled=p[2].strip() in ("1", "true", "x"))
    first, last = month_bounds(a.month)
    keep = [e for e in ev.values() if str(first) <= e["start"][:10] <= str(last)]
    keep.sort(key=lambda e: e["start"])
    path.write_text(json.dumps(keep, ensure_ascii=False))
    print(f"meetings: {len(keep)} events in {a.month} ({sum(not e['cancelled'] for e in keep)} not cancelled) -> {path}")


# ---------------------------------------------------------------- onvue state
def parse_verify(a):
    """--data: the JSON the verify JS returns, {"month":"YYYY-MM","days":{"DD":["H:MM","holiday?"]}}."""
    raw = a.data.strip()
    if raw.startswith("@"):
        raw = Path(raw[1:]).expanduser().read_text()
    if "NOT_LOGGED_IN" in raw:
        sys.exit("OnVue is not logged in in this Chrome profile")
    j = json.loads(raw)
    if isinstance(j, str):
        j = json.loads(j)
    if j.get("month") != a.month:
        sys.exit(f"verify data is for {j.get('month')}, not {a.month}")
    st = {}
    for dd, v in j["days"].items():
        h, mi = v[0].split(":")
        st[f"{a.month}-{int(dd):02d}"] = dict(minutes=int(h) * 60 + int(mi), holiday=(v[1] if len(v) > 1 else None))
    return st


def cmd_onvue_state(a):
    st = parse_verify(a)
    (mdir(a.month) / "onvue.json").write_text(json.dumps(st, ensure_ascii=False))
    filled = {d: v for d, v in st.items() if v["minutes"]}
    print(f"onvue: {len(st)} days read, {len(filled)} already with hours"
          + (": " + ", ".join(f"{d[8:]}={hm(v['minutes'])}" for d, v in sorted(filled.items())) if filled else ""))
    hol = [f"{d[8:]} {v['holiday']}" for d, v in sorted(st.items()) if v["holiday"]]
    if hol:
        print("onvue holidays: " + ", ".join(hol))


# ---------------------------------------------------------------- plan
def clean_title(t):
    t = re.sub(r"^(\s*\[[^\]]+\]\s*)+", "", t or "").strip()
    return re.sub(r"\s+", " ", t)


def parent_tag(t):
    tags = re.findall(r"\[([^\]]+)\]", t or "")
    tags = [x for x in tags if not re.fullmatch(r"(?i)dev( back| front)?|po|qa", x)]
    return " ".join(tags[:2])


def short_subject(s):
    s = re.sub(r"(?i)^(cancelad[oa]|re|enc|fw):\s*", "", s).strip(" -|:()")
    return re.sub(r"\s+", " ", s)


def meeting_blocks(day, meetings):
    """Minute timeline: each minute belongs to the shortest event covering it, so a daily inside a
    long test session counts once. Returns {(kind, project): (minutes, [subjects])}."""
    evs = []
    for e in meetings:
        if e["cancelled"] or e["start"][:10] != str(day):
            continue
        if any(re.search(p, e["subject"]) for p in CFG["meetings"]["ignore"]):
            continue
        s = dt.datetime.fromisoformat(e["start"]); en = dt.datetime.fromisoformat(e["end"])
        if en.date() != s.date():
            en = dt.datetime.combine(s.date(), dt.time(23, 59))
        if en <= s:
            continue
        r = rule_for(CFG["meetings"]["rules"], e["subject"])
        evs.append((en - s, s, en, r["kind"], r["project"], short_subject(e["subject"])))
    evs.sort(key=lambda x: x[0])
    owner = {}
    for _, s, en, kind, proj, subj in evs:
        t = s
        while t < en:
            owner.setdefault(t, (kind, proj, subj))
            t += dt.timedelta(minutes=1)
    out = {}
    for kind, proj, subj in owner.values():
        mins, subs = out.get((kind, proj), (0, []))
        if subj not in subs:
            subs.append(subj)
        out[(kind, proj)] = (mins + 1, subs)
    return out


def dev_candidates(day, items, today):
    sday = str(day)
    tasks = [i for i in items if i["type"] != "User Story"]
    scored = []
    for i in tasks:
        a, c = i["activated"], i["closed"]
        w, span = 0, 999
        if a:
            span = (dt.date.fromisoformat(c or str(today)) - dt.date.fromisoformat(a)).days
        if c == sday and span <= 14:
            w = 3  # finished that day (bulk closes of old items do not count)
        elif a == sday:
            w = 2
        elif a and a <= sday and ((c and sday <= c) or (not c and i["state"] not in ("New", "Removed") and sday <= str(today))):
            w = 1 if span <= 10 else 0.5
        if w:
            scored.append((w, span, i))
    scored.sort(key=lambda x: (-x[0], x[1], x[2]["id"]))
    # quiet days (nothing started or finished): rotate the open tasks so the text varies day to day
    if scored and scored[0][0] < 2:
        k = day.toordinal() % len(scored)
        scored = scored[k:] + scored[:k]
    scored = [(w, i) for w, _, i in scored]
    created = [i for i in tasks if i["created"] == sday and i["created_by_me"]]
    return [i for _, i in scored], created


def describe_dev(items):
    by_parent = defaultdict(list)
    for i in items:
        by_parent[parent_tag(i["parent_title"]) or clean_title(i["parent_title"])[:40]].append(i)
    parts = []
    for tag, its in by_parent.items():
        body = "; ".join(f"{clean_title(i['title'])} (#{i['id']})" for i in its)
        parts.append(f"{tag}: {body}" if tag else body)
    txt = "Desenvolvimento: " + " | ".join(parts)
    return txt if len(txt) <= 400 else txt[:397] + "..."


def describe_refinement(created):
    tags = []
    for i in created:
        t = parent_tag(i["parent_title"]) or clean_title(i["parent_title"])[:40]
        if t and t not in tags:
            tags.append(t)
    ids = sorted(i["id"] for i in created)
    return f"Refinamento e quebra de tarefas: {', '.join(tags[:4]) or 'backlog da sprint'} (#{ids[0]} a #{ids[-1]})"


def project_of_items(items):
    votes = defaultdict(int)
    for i in items:
        votes[rule_for(CFG["dev"]["rules"], f"{i['title']} {i['parent_title']}")["project"]] += 1
    return max(votes, key=votes.get) if votes else CFG["default_project"]


def schedule(day, blocks):
    """blocks: [(minutes, project, text)] -> entries laid from day.start, split around lunch."""
    c = CFG["day"]
    t = dt.datetime.combine(day, dt.time.fromisoformat(c["start"]))
    ls = dt.datetime.combine(day, dt.time.fromisoformat(c["lunch_start"]))
    le = dt.datetime.combine(day, dt.time.fromisoformat(c["lunch_end"]))
    out = []
    for mins, proj, text in blocks:
        while mins > 0:
            if ls <= t < le:
                t = le
            chunk = min(mins, int((ls - t).total_seconds() // 60)) if t < ls else mins
            out.append(dict(data=t.strftime("%Y-%m-%dT%H:%M"), minutos=chunk, projeto=proj, comentario=text))
            t += dt.timedelta(minutes=chunk)
            mins -= chunk
    return out


def rnd(m, slot):
    return int(round(m / slot)) * slot


def cmd_plan(a):
    md = mdir(a.month)
    items = json.loads((md / "azure.json").read_text()) if (md / "azure.json").exists() else []
    meetings = json.loads((md / "meetings.json").read_text()) if (md / "meetings.json").exists() else []
    onvue = json.loads((md / "onvue.json").read_text()) if (md / "onvue.json").exists() else {}
    if not items:
        print("warning: no Azure items (run `azure` first)", file=sys.stderr)
    if not (md / "meetings.json").exists():
        print("warning: no meetings loaded (run `meetings` first)", file=sys.stderr)
    days = [d for d in business_days(a.month, md) if not a.until or d.day <= a.until]
    today = dt.date.today()
    c, slot = CFG["day"], CFG["day"]["slot_minutes"]
    day_min = c["hours"] * 60
    qa = CFG["qa"]
    all_days = business_days(a.month, md)
    qa_days = set(all_days[-qa["last_business_days"]:]) if qa.get("min_hours_per_day") else set()
    entries, rows, skipped, prev_dev = [], [], [], None
    for d in days:
        if onvue.get(str(d), {}).get("minutes"):
            skipped.append((d, onvue[str(d)]["minutes"]))
            continue
        mb = meeting_blocks(d, meetings)
        blocks = []  # (minutes, projectKey, text, kind)
        for (kind, proj), (mins, subs) in sorted(mb.items(), key=lambda kv: kv[0][0] != "meeting"):
            mins = rnd(mins, slot)
            if not mins:
                continue
            if kind == "qa":
                text = f"{qa['text']}: " + "; ".join(subs)
            else:
                text = ("Reunião: " if len(subs) == 1 else "Reuniões: ") + "; ".join(subs)
            blocks.append([mins, proj, text, kind])
        if d in qa_days:
            have = sum(b[0] for b in blocks if b[3] == "qa")
            need = qa["min_hours_per_day"] * 60 - have
            if need > 0:
                blocks.append([need, qa["project"], qa["text"], "qa"])
        # never more than a day: trim QA first, then the longest meeting block
        while sum(b[0] for b in blocks) > day_min:
            over = sum(b[0] for b in blocks) - day_min
            b = max(blocks, key=lambda b: (b[3] == "qa", b[0]))
            b[0] -= min(over, b[0])
            blocks = [x for x in blocks if x[0] > 0]
        left = day_min - sum(b[0] for b in blocks)
        if left > 0:
            cands, created = dev_candidates(d, items, today)
            dev = []
            top = cands[:CFG["dev"]["max_items_per_day"]]
            worked = {i["id"] for i in cands if i["activated"] == str(d) or i["closed"] == str(d)}
            # tasks created that day count as refinement only when they were not also worked that day
            created = [i for i in created if i["id"] not in worked]
            if len(created) >= CFG["dev"]["refinement_min_created"]:
                dev.append((project_of_items(created), describe_refinement(created)))
            if top:
                groups = defaultdict(list)
                for i in top:
                    groups[rule_for(CFG["dev"]["rules"], f"{i['title']} {i['parent_title']}")["project"]].append(i)
                for proj, its in groups.items():
                    dev.append((proj, describe_dev(its)))
            if not dev:
                dev = prev_dev or [(CFG["default_project"], "Desenvolvimento nas tarefas da sprint")]
            prev_dev = dev
            share = [rnd(left / len(dev), slot)] * len(dev)
            share[-1] = left - sum(share[:-1])
            for (proj, text), mins in zip(dev, share):
                if mins > 0:
                    blocks.append([mins, proj, text, "dev"])
        ents = schedule(d, [(b[0], b[1], b[2]) for b in blocks])
        entries += ents
        rows.append((d, blocks))
    plan = dict(month=a.month, cliente_id=CFG["onvue"]["cliente_id"], entries=[
        dict(e, projeto=CFG["projects"][e["projeto"]]["id"], projeto_key=e["projeto"]) for e in entries])
    (md / "plan.json").write_text(json.dumps(plan, ensure_ascii=False, indent=0))
    # summary
    tot = defaultdict(int); kinds = defaultdict(int)
    lines = [f"# OnVue {a.month}", "", "| Dia | Reuniões | QA | Dev | Projetos |", "|---|---|---|---|---|"]
    for d, blocks in rows:
        k = defaultdict(int); pj = defaultdict(int)
        for m, p, _, kind in blocks:
            k[kind] += m; pj[p] += m; tot[p] += m; kinds[kind] += m
        lines.append(f"| {WD[d.weekday()]} {d:%d/%m} | {hm(k['meeting'])} | {hm(k['qa'])} | {hm(k['dev'])} | "
                     + ", ".join(f"{p} {hm(m)}" for p, m in pj.items()) + " |")
    lines += ["", f"Total: {hm(sum(tot.values()))} em {len(rows)} dias úteis, {len(entries)} lançamentos.",
              "Por tipo: " + ", ".join(f"{k} {hm(v)}" for k, v in kinds.items()),
              "Por projeto: " + ", ".join(f"{CFG['projects'][p]['name']} {hm(v)}" for p, v in tot.items())]
    hol = sorted((d, n) for d, n in holidays(int(a.month[:4]), md).items() if d.strftime("%Y-%m") == a.month and d.weekday() < 5)
    if hol:
        lines.append("Feriados fora: " + ", ".join(f"{d:%d/%m} {n}" for d, n in hol))
    if skipped:
        lines.append("Já lançados no OnVue (pulados): " + ", ".join(f"{d:%d/%m} ({hm(m)})" for d, m in skipped))
    (md / "plan.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))
    if a.details:
        print()
        for e in plan["entries"]:
            print(f"{e['data']} {hm(e['minutos']):>5} {e['projeto_key']:<9} {e['comentario']}")
    print(f"\nplan -> {md / 'plan.json'}")


# ---------------------------------------------------------------- js
VERIFY_JS = r"""await (async()=>{const M='__MONTH__';const [y,m]=M.split('-').map(Number);
const first=new Date(Date.UTC(y,m-1,1)),last=new Date(Date.UTC(y,m,0));
let mon=new Date(first);mon.setUTCDate(mon.getUTCDate()-((mon.getUTCDay()+6)%7));
const out={};const iso=d=>d.toISOString().slice(0,10);
for(;mon<=last;mon.setUTCDate(mon.getUTCDate()+7)){
 const h=await(await fetch('/me?start_date='+iso(mon),{credentials:'same-origin'})).text();
 if(/sign_in/.test(h)&&!/Total:/.test(h))return 'NOT_LOGGED_IN';
 const t=new DOMParser().parseFromString(h,'text/html').querySelector('main').textContent.replace(/\s+/g,' ');
 const re=/(Seg|Ter|Qua|Qui|Sex), (\d+)\.(.*?)Total: (\d+:\d+)/g;let x;const W=['Seg','Ter','Qua','Qui','Sex'];
 while((x=re.exec(t))){const d=new Date(mon);d.setUTCDate(d.getUTCDate()+W.indexOf(x[1]));
  if(d.getUTCDate()!=+x[2])continue;const k=iso(d);if(k.slice(0,7)!==M||out[k.slice(8)])continue;
  const hol=x[3].trim();out[k.slice(8)]=hol&&hol.length<60?[x[4],hol]:[x[4]];}}
return JSON.stringify({month:M,days:out});})()"""

SUBMIT_JS = r"""await (async()=>{const P=__PLAN__;
const tok=document.querySelector('meta[name=csrf-token]')?.content;if(!tok)return 'NO_CSRF (open /me first)';
const post=async e=>{const fd=new FormData();fd.append('authenticity_token',tok);
 fd.append('execucoes_externa[tipo_horas]','normal');fd.append('execucoes_externa[horas]',Math.floor(e[1]/60));
 fd.append('execucoes_externa[minutos]',e[1]%60);fd.append('execucoes_externa[data]',e[0]);
 fd.append('execucoes_externa[cliente_id]',P.c);fd.append('execucoes_externa[projeto_id]',e[2]);
 fd.append('execucoes_externa[comentario]',P.t[e[3]]);
 for(let i=0;i<3;i++){try{const r=await fetch('/execucoes_externas',{method:'POST',body:fd,credentials:'same-origin',
  headers:{'Accept':'text/vnd.turbo-stream.html, text/html','X-CSRF-Token':tok}});if(r.status<400)return null;
  if(r.status<500)return e[0]+' '+r.status;}catch(err){}await new Promise(r=>setTimeout(r,800*(i+1)));}return e[0]+' failed';};
const bad=[];for(let i=0;i<P.e.length;i+=4){const r=await Promise.all(P.e.slice(i,i+4).map(post));bad.push(...r.filter(Boolean));}
return JSON.stringify({sent:P.e.length,failed:bad});})()"""


def cmd_js(a):
    if a.kind == "verify":
        print(VERIFY_JS.replace("__MONTH__", a.month))
        return
    plan = json.loads((mdir(a.month) / "plan.json").read_text())
    texts, idx, rows = [], {}, []
    for e in plan["entries"]:
        if e["comentario"] not in idx:
            idx[e["comentario"]] = len(texts); texts.append(e["comentario"])
        rows.append([e["data"], e["minutos"], e["projeto"], idx[e["comentario"]]])
    P = json.dumps(dict(c=plan["cliente_id"], t=texts, e=rows), ensure_ascii=False, separators=(",", ":"))
    js = SUBMIT_JS.replace("__PLAN__", P)
    out = mdir(a.month) / "submit.js"
    out.write_text(js)
    print(js)


# ---------------------------------------------------------------- check / done / trigger
def cmd_check(a):
    md = mdir(a.month)
    st = {d: v["minutes"] for d, v in parse_verify(a).items()}
    want = CFG["day"]["hours"] * 60
    days = [d for d in business_days(a.month, md) if not a.until or d.day <= a.until]
    bad = [(d, st.get(str(d), 0)) for d in days if st.get(str(d), 0) != want]
    total = sum(st.get(str(d), 0) for d in days)
    print(f"OnVue {a.month}: {hm(total)} de {hm(want * len(days))} ({len(days)} dias úteis)")
    if bad:
        print("Dias fora de " + hm(want) + ": " + ", ".join(f"{d:%d/%m}={hm(m)}" for d, m in bad))
        sys.exit(1)
    if a.until and days[-1] != business_days(a.month, md)[-1]:
        print(f"OK: dias úteis até {a.until:02d} com {hm(want)} (mês ainda aberto)"); return
    (md / "DONE").write_text(dt.datetime.now().isoformat(timespec="seconds") + "\n")
    print("OK: todos os dias úteis com " + hm(want) + "; mês marcado como concluído.")


def cmd_done(a):
    (mdir(a.month) / "DONE").write_text(dt.datetime.now().isoformat(timespec="seconds") + " (manual)\n")
    print(f"{a.month} marked done")


def cmd_days(a):
    md = mdir(a.month)
    bd = business_days(a.month, md)
    print(f"{a.month}: {len(bd)} dias úteis, {len(bd) * CFG['day']['hours']} h; disparo em {trigger_day(a.month):%d/%m}")
    print(" ".join(f"{d:%d}" for d in bd))


def cmd_should_run(a):
    m = cur_month()
    md = mdir(m)
    today = dt.date.today()
    if (md / "DONE").exists():
        print(f"{m}: already done"); sys.exit(1)
    td = trigger_day(m)
    if today < td:
        print(f"{m}: trigger day is {td}"); sys.exit(1)
    if (md / f"launched-{today}").exists() and not a.force:
        print(f"{m}: already launched today"); sys.exit(1)
    if not a.dry_run:
        (md / f"launched-{today}").write_text("")
    print(m)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = p.add_subparsers(dest="cmd", required=True)
    def add(name, fn, **kw):
        s = sp.add_parser(name, **kw); s.set_defaults(fn=fn)
        s.add_argument("--month", default=cur_month(), help="YYYY-MM (default: current month)")
        return s
    add("days", cmd_days)
    s = add("should-run", cmd_should_run); s.add_argument("--dry-run", action="store_true"); s.add_argument("--force", action="store_true")
    add("azure", cmd_azure)
    s = add("meetings", cmd_meetings)
    s.add_argument("--files", nargs="*", help="tool-result files saved by outlook_calendar_search")
    s.add_argument("--tsv", help="file or '-' (stdin): start<TAB>end<TAB>cancelled<TAB>subject")
    s.add_argument("--reset", action="store_true", help="drop events loaded before")
    s = add("onvue-state", cmd_onvue_state); s.add_argument("--data", required=True)
    s = add("plan", cmd_plan); s.add_argument("--details", action="store_true"); s.add_argument("--until", type=int, help="last day of the month to plan (DD)")
    s = add("js", cmd_js); s.add_argument("kind", choices=["verify", "submit"])
    s = add("check", cmd_check); s.add_argument("--data", required=True); s.add_argument("--until", type=int)
    add("done", cmd_done)
    a = p.parse_args()
    a.fn(a)


if __name__ == "__main__":
    main()
