//! The panel: a fixed 80×24 drawing (the herdr popup is 84×28), centered when the window is bigger.
//! Row by row: the chain VPN → SSO → Tunnel ⇉ databases (2–8), GitHub and the herdr bar line
//! (10–13), what to do next (15–21), keys (22). `cargo test -- --nocapture draws_the_chain` prints it.

use crate::checks::{DbCheck, DbSt, Snapshot, St, TunSt, Tunnel};
use crate::cmd::cut;
use crate::chain;
use crate::theme::Palette;
use ratatui::Frame;
use ratatui::buffer::Buffer;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, BorderType, Widget};
use std::collections::{HashMap, VecDeque};
use std::time::{Duration, SystemTime};

pub const W: u16 = 80;
pub const H: u16 = 24;

pub struct View<'a> {
    pub snap: &'a Snapshot,
    pub checking: bool,
    pub pal: Palette,
    pub next_in: Option<Duration>,
    pub notice: Option<&'a str>,
    pub hist: &'a Hist,
}

pub fn sym(st: St) -> &'static str {
    match st {
        St::Ok => "●",
        St::Warn => "◐",
        St::Fail => "✕",
        St::Pending => "◌",
    }
}

fn color(p: &Palette, st: St) -> ratatui::style::Color {
    match st {
        St::Ok => p.ok,
        St::Warn => p.warn,
        St::Fail => p.fail,
        St::Pending => p.muted,
    }
}

pub fn tun_st(t: &Tunnel) -> St {
    match t.st {
        TunSt::Open => St::Ok,
        TunSt::Reconnecting => St::Warn,
        TunSt::Dropped | TunSt::Closed => St::Fail,
    }
}

pub fn db_st(d: &DbCheck) -> St {
    match d.st {
        DbSt::Ok => St::Ok,
        DbSt::NoPass => St::Warn,
        DbSt::NoTunnel | DbSt::Fail => St::Fail,
    }
}

/// What herdr's bar shows for this snapshot: the same rules as herdr/scripts/pulse-status.sh.
pub fn summary(s: &Snapshot) -> (St, String) {
    if s.at.is_none() {
        return (St::Pending, "◌ pulse checking".into());
    }
    let kv = s.state();
    let g = |k: &str| kv.iter().find(|(a, _)| *a == k).map(|(_, v)| v.as_str()).unwrap_or("");
    let (vpn, sso, tun, db, gh, ms) = (g("vpn_state"), g("sso_state"), g("tun_state"), g("db_state"), g("gh_state"), g("db_ms"));
    if db == "ok" {
        if sso != "ok" {
            (St::Warn, "◐ pulse sso expired".into())
        } else if gh == "fail" {
            (St::Warn, "◐ pulse github no access".into())
        } else if ms.is_empty() {
            (St::Ok, "● pulse ok".into())
        } else {
            (St::Ok, format!("● pulse ok {ms}ms"))
        }
    } else if vpn != "ok" {
        (St::Fail, "✕ pulse vpn off".into())
    } else if sso != "ok" {
        (St::Fail, "✕ pulse sso expired".into())
    } else if tun != "ok" {
        (St::Fail, "✕ pulse tunnel closed".into())
    } else if db == "nopass" {
        (St::Warn, "◐ pulse no db password".into())
    } else if db.is_empty() {
        (St::Pending, "◌ pulse checking".into())
    } else {
        (St::Fail, "✕ pulse db not responding".into())
    }
}

/// What to do, one line per broken link (most important first).
pub fn hints(s: &Snapshot) -> Vec<(St, String)> {
    let mut h = Vec::new();
    if s.at.is_none() {
        return vec![(St::Pending, "checking the links…".into())];
    }
    match s.vpn.st {
        St::Ok => {}
        St::Warn => h.push((St::Warn, "VPN connecting — wait for FortiClient".into())),
        _ => h.push((St::Fail, "VPN off — connect FortiClient".into())),
    }
    // a link down only because one above it is down is waiting, as in the tree: no hint of its own
    let vpn_ok = s.vpn.st == St::Ok;
    if vpn_ok && s.sso.st != St::Ok {
        h.push((St::Fail, format!("AWS SSO expired — l runs aws sso login --profile {}", s.profile)));
    }
    let up_ok = vpn_ok && s.sso.st == St::Ok;
    for t in s.tunnels.iter().filter(|_| up_ok) {
        match t.st {
            TunSt::Open => {}
            TunSt::Reconnecting => h.push((St::Warn, format!("tunnel {} reconnecting (wiipo-tunnel log {})", t.name, t.name))),
            TunSt::Dropped => h.push((St::Fail, format!("tunnel {} dropped — reopened as soon as VPN and SSO are ok", t.name))),
            TunSt::Closed => h.push((St::Fail, format!("tunnel {} closed — t opens the tunnels (wiipo-tunnel up all)", t.name))),
        }
    }
    if up_ok && s.tunnels.is_empty() && s.tun.st != St::Ok {
        h.push((St::Fail, format!("no tunnels: {} — see ~/.config/wiipo-tunnel/config", s.tun.text)));
    }
    let feed_ok = |port: u16| s.tunnels.iter().find(|t| t.port == port).is_none_or(|t| t.st == TunSt::Open);
    for d in s.dbs.iter().filter(|d| d.st == DbSt::NoPass || (up_ok && feed_ok(d.port))) {
        match d.st {
            DbSt::Ok | DbSt::NoTunnel => {}
            DbSt::NoPass => h.push((St::Warn, format!("{}: no password — lazysql-kc set {}", d.label, d.detail))),
            DbSt::Fail => h.push((St::Fail, format!("{}: {}", d.label, d.detail))),
        }
    }
    if s.dbs.is_empty() {
        h.push((St::Warn, "no databases in the lazysql config".into()));
    }
    if s.gh.st != St::Ok {
        h.push((St::Warn, format!("GitHub: no access — gh auth status ({})", s.gh.sub)));
    }
    if h.is_empty() {
        h.push((St::Ok, "all links up".into()));
    }
    h
}

pub fn draw(f: &mut Frame, v: &View) {
    let area = f.area();
    let r = Rect {
        x: area.x + area.width.saturating_sub(W) / 2,
        y: area.y + area.height.saturating_sub(H) / 2,
        width: W.min(area.width),
        height: H.min(area.height),
    };
    render(f.buffer_mut(), r, v);
}

/// Latency history per database (label → last rounds, None when it did not answer), for the sparklines.
pub type Hist = HashMap<&'static str, VecDeque<Option<u64>>>;
pub const HIST_LEN: usize = 12;

pub fn push_hist(h: &mut Hist, s: &Snapshot) {
    for d in &s.dbs {
        let q = h.entry(d.label).or_default();
        q.push_back(if d.st == DbSt::Ok { d.ms } else { None });
        while q.len() > HIST_LEN {
            q.pop_front();
        }
    }
}

/// ▁▂▃… scaled between the window's min and max (a flat line when they are close).
pub fn spark(q: &VecDeque<Option<u64>>) -> Vec<(char, bool)> {
    const BARS: [char; 8] = ['▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'];
    let vals: Vec<u64> = q.iter().flatten().copied().collect();
    let (lo, hi) = (vals.iter().min().copied().unwrap_or(0), vals.iter().max().copied().unwrap_or(0));
    let range = (hi - lo).max(60) as f64;
    q.iter()
        .map(|v| match v {
            Some(v) => (BARS[(1.0 + (*v - lo) as f64 / range * 6.0).round() as usize], true),
            None => ('·', false), // drawn dimmed: no answer that round
        })
        .collect()
}

const SPINNER: [&str; 10] = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];

// columns inside the frame
const C_RAIL: u16 = 3;
const C_NAME: u16 = 6;
const C_END: u16 = 77;

pub fn render(buf: &mut Buffer, r: Rect, v: &View) {
    let p = &v.pal;
    let s = v.snap;
    let pending = s.at.is_none();
    let txt = Style::new().fg(p.fg);
    let muted = Style::new().fg(p.muted);
    let dim = Style::new().fg(p.dim);
    let stc = |st: St| Style::new().fg(color(p, st));
    let (bst, bar) = summary(s);

    // ── frame: title + overall dot left, clock right, keys in the bottom border
    let right = if v.checking {
        let i = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).map_or(0, |d| d.as_millis() / 100) as usize;
        Line::from(vec![Span::styled(SPINNER[i % SPINNER.len()], Style::new().fg(p.accent)), Span::styled(" checking ", muted)])
    } else if let Some(at) = s.at {
        let mut sp = vec![Span::styled(format!(" {}", clock(at)), muted), Span::styled(format!(" · {:.1}s", s.took.as_secs_f32()), dim)];
        if let Some(d) = v.next_in {
            sp.push(Span::styled(format!(" · next {:>2}s ", d.as_secs()), dim));
        } else {
            sp.push(Span::raw(" "));
        }
        Line::from(sp)
    } else {
        Line::default()
    };
    let mut keys = Vec::new();
    for (i, (k, what)) in [("r", "check"), ("t", "tunnels"), ("l", "sso login"), ("q", "hide"), ("Q", "quit")].into_iter().enumerate() {
        keys.push(Span::raw(if i == 0 { " " } else { "  " }));
        keys.push(Span::styled(k, Style::new().fg(p.info).add_modifier(Modifier::BOLD)));
        keys.push(Span::styled(format!(" {what}"), muted));
    }
    keys.push(Span::raw(" "));
    Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(p.border))
        .title(Line::from(vec![
            Span::raw(" "),
            Span::styled(sym(bst), stc(bst)),
            Span::styled(" wiipo pulse ", Style::new().fg(p.accent).add_modifier(Modifier::BOLD)),
        ]))
        .title_top(right.right_aligned())
        .title_bottom(Line::from(keys).centered())
        .render(r, buf);

    let put = |buf: &mut Buffer, dx: u16, dy: u16, t: &str, st: Style| {
        if dx < r.width.saturating_sub(1) && dy < r.height.saturating_sub(1) {
            buf.set_stringn(r.x + dx, r.y + dy, t, (r.width - 1 - dx) as usize, st);
        }
    };
    let rule = |buf: &mut Buffer, dy: u16, label: &str| {
        put(buf, C_RAIL, dy, label, Style::new().fg(p.muted).add_modifier(Modifier::BOLD));
        let x = C_RAIL + label.chars().count() as u16 + 1;
        put(buf, x, dy, &"─".repeat(C_END.saturating_sub(x) as usize), Style::new().fg(p.border));
    };

    let issues = hints(s);
    let first_bad = issues.iter().find(|(st, _)| *st != St::Ok);

    // ── headline, row 2: the state in words, and what herdr's bar shows
    let (hst, head) = match first_bad {
        _ if pending => (St::Pending, "checking the links…".to_string()),
        None => (St::Ok, "All links up".to_string()),
        Some((st, t)) => {
            let short = t.split(" — ").next().unwrap_or(t);
            let n = issues.len();
            let more = if n > 1 { format!("  +{} more", n - 1) } else { String::new() };
            (*st, format!("{}{more}", capitalize(short)))
        }
    };
    put(buf, C_RAIL, 2, sym(hst), stc(hst));
    put(buf, C_NAME - 1, 2, &cut(&head, 44), Style::new().fg(if hst == St::Ok { p.fg } else { color(p, hst) }).add_modifier(Modifier::BOLD));
    let barw = bar.chars().count() as u16;
    put(buf, C_END - barw - 7, 2, "herdr", dim);
    put(buf, C_END - barw, 2, &bar, stc(bst));

    // ── the chain, from row 4
    let g = chain::graph(s, v.hist);
    let below = chain::draw(&mut chain::Pen { buf, r, pal: p }, &g);

    // ── next steps, under the chain to the bottom
    let top = (below + 1).min(H - 4);
    rule(buf, top, "next");
    let mut lines: Vec<(Span, String)> = Vec::new();
    if let Some(n) = v.notice {
        lines.push((Span::styled("›", Style::new().fg(p.accent).add_modifier(Modifier::BOLD)), n.to_string()));
    }
    if pending {
        lines.push((Span::styled(SPINNER[0], stc(St::Pending)), "first round running…".into()));
    } else if first_bad.is_none() {
        lines.push((Span::styled("✓", stc(St::Ok)), "nothing to do".into()));
    } else {
        for (st, t) in issues.iter().filter(|(st, _)| *st != St::Ok) {
            lines.push((Span::styled(sym(*st), stc(*st)), t.clone()));
        }
    }
    for (i, (mark, t)) in lines.iter().take((H - 2 - top) as usize).enumerate() {
        let dy = top + 1 + i as u16;
        put(buf, C_RAIL, dy, &mark.content, mark.style);
        put(buf, C_NAME - 1, dy, &cut(t, (C_END - C_NAME + 1) as usize), if first_bad.is_none() && v.notice.is_none() { muted } else { txt });
    }
}

fn capitalize(s: &str) -> String {
    let mut c = s.chars();
    c.next().map_or(String::new(), |f| f.to_uppercase().chain(c).collect())
}

/// Local HH:MM:SS.
fn clock(t: SystemTime) -> String {
    let secs = t.duration_since(SystemTime::UNIX_EPOCH).map_or(0, |d| d.as_secs()) as libc::time_t;
    // SAFETY: localtime_r fills the tm we own
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    unsafe { libc::localtime_r(&secs, &mut tm) };
    format!("{:02}:{:02}:{:02}", tm.tm_hour, tm.tm_min, tm.tm_sec)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::checks::{DbCheck, Item, Tunnel};
    use ratatui::Terminal;
    use ratatui::backend::TestBackend;

    pub fn sample(ok: bool) -> Snapshot {
        let st = if ok { St::Ok } else { St::Fail };
        Snapshot {
            at: Some(SystemTime::now()),
            took: Duration::from_millis(1800),
            profile: "dev".into(),
            vpn: Item { st, text: if ok { "connected" } else { "off" }.into(), sub: "FortiClient".into() },
            sso: Item { st: St::Ok, text: "valid".into(), sub: "dev Dev".into() },
            tun: Item { st: St::Warn, text: "partial".into(), sub: "".into() },
            tunnels: vec![
                Tunnel { name: "sql".into(), port: 14330, st: TunSt::Open },
                Tunnel { name: "pg".into(), port: 15432, st: TunSt::Closed },
            ],
            dbs: vec![
                DbCheck { label: "SQL Server", database: "appdb".into(), port: 14330, st: DbSt::Ok, ms: Some(42), detail: "".into() },
                DbCheck { label: "Postgres", database: "postgres".into(), port: 15432, st: DbSt::NoTunnel, ms: None, detail: "".into() },
            ],
            gh: Item { st: St::Ok, text: "ok".into(), sub: "someone".into() },
        }
    }

    fn screen(s: &Snapshot, w: u16, h: u16) -> Vec<String> {
        let mut t = Terminal::new(TestBackend::new(w, h)).unwrap();
        let mut hist = Hist::new();
        for ms in [40, 44, 41, 90, 43, 42] {
            let mut x = s.clone();
            if let Some(d) = x.dbs.first_mut() {
                d.ms = Some(ms);
            }
            push_hist(&mut hist, &x);
        }
        let v = View { snap: s, checking: false, pal: crate::theme::palette("prom-wiki"), next_in: Some(Duration::from_secs(12)), notice: None, hist: &hist };
        t.draw(|f| draw(f, &v)).unwrap();
        let b = t.backend().buffer().clone();
        (0..h).map(|y| (0..w).map(|x| b[(x, y)].symbol().to_string()).collect::<String>()).collect()
    }

    #[test]
    fn draws_the_chain_as_a_tree_of_boxes_in_80x24() {
        let rows = screen(&sample(true), 80, 24);
        let all = rows.join("\n");
        eprintln!("{all}");
        for want in ["● wiipo pulse", "╭ VPN ", "╭ AWS SSO ", "╭ tunnel sql ", "╭ SQL Server ", "╭ Postgres ", "╭ GitHub ", "42 ms", "herdr  ● pulse ok 42ms", "tunnel pg closed — t opens", "Q quit"] {
            assert!(all.contains(want), "missing {want:?}\n{all}");
        }
        // edges: VPN → SSO (┬ on VPN's bottom border, ┤ into SSO), SSO → each lane, tunnel ├──┤ database
        assert!(rows[6].contains('┬'), "{all}");
        assert!(rows.iter().any(|r| r.contains("╰─┤")), "{all}");
        assert!(rows.iter().any(|r| r.contains("├──┤")), "{all}");
        assert!(rows[0].starts_with('╭') && rows[0].ends_with('╮'));
        assert!(rows[23].starts_with('╰') && rows[23].ends_with('╯'));
    }

    #[test]
    fn a_link_down_because_of_one_above_waits_on_it() {
        let mut s = sample(false);
        s.sso.st = St::Fail;
        let all = screen(&s, 80, 24).join("\n");
        eprintln!("{all}");
        assert!(all.contains("waiting on VPN"), "{all}");
        // only the first break gets a hint
        assert!(all.contains("VPN off — connect FortiClient") && !all.contains("aws sso login --profile") && !all.contains("t opens"), "{all}");
        let _ = screen(&s, 40, 10);
        let _ = screen(&Snapshot::default(), 80, 24);
    }

    #[test]
    fn broken_vpn_shows_in_the_bar_line() {
        let all = screen(&sample(false), 80, 24).join("\n");
        assert!(all.contains("VPN off — connect FortiClient"), "{all}");
        // the main database still answers, so the bar reports ok (same rule as pulse-status.sh)
        assert!(all.contains("● pulse ok 42ms"), "{all}");
    }

    #[test]
    fn centered_in_a_bigger_window_and_clipped_in_a_smaller_one() {
        let rows = screen(&sample(true), 84, 28);
        assert!(rows[2].contains("╭ ● wiipo pulse"));
        assert!(rows[2].starts_with("  ╭"));
        let _ = screen(&sample(true), 40, 10); // must not panic
    }

    #[test]
    fn pending_snapshot() {
        let all = screen(&Snapshot::default(), 80, 24).join("\n");
        assert!(all.contains("checking the links"));
    }
}
