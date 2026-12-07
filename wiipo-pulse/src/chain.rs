//! The dependency chain VPN → AWS SSO → tunnel → database, drawn as a tree of boxes: each link sits
//! under the one it depends on, a tunnel and the database it feeds share a row, and GitHub (which
//! depends on none of them) stands apart on the right. A link that is down only because a link above
//! it is down shows as "waiting on X" (○, dimmed) instead of as its own failure, so the eye goes to
//! the first real break. Edges are lit (ok color) while the link they leave is up.

use crate::checks::{DbCheck, DbSt, Item, Snapshot, St, TunSt};
use crate::cmd::cut;
use crate::theme::Palette;
use crate::ui::{Hist, db_st, spark, sym, tun_st};
use ratatui::buffer::Buffer;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, BorderType, Widget};

/// First row of the tree inside the 80×24 frame.
const TOP: u16 = 4;
/// Box rows: border, content, border.
const BOX_H: u16 = 3;

#[derive(Clone, Default)]
pub struct Node {
    pub st: St,
    /// short name: "VPN", "SSO", "sql", "SQL Server"
    pub name: String,
    pub value: String,
    pub detail: String,
    /// the link above that keeps this one down
    pub waiting: Option<String>,
    pub spark: Vec<(char, bool)>,
}

impl Node {
    fn ok(&self) -> bool {
        self.st == St::Ok
    }
    fn value_text(&self) -> String {
        match &self.waiting {
            Some(w) => format!("waiting on {w}"),
            None => self.value.clone(),
        }
    }
}

pub struct Lane {
    pub tunnel: Option<Node>,
    pub db: Option<Node>,
}

pub struct Graph {
    pub vpn: Node,
    pub sso: Node,
    pub lanes: Vec<Lane>,
    pub gh: Node,
}

fn item(name: &str, i: &Item, pending: bool) -> Node {
    Node {
        st: if pending { St::Pending } else { i.st },
        name: name.into(),
        value: if pending { "…".into() } else { i.text.clone() },
        detail: i.sub.clone(),
        ..Node::default()
    }
}

pub fn graph(s: &Snapshot, hist: &Hist) -> Graph {
    let pending = s.at.is_none();
    let vpn = item("VPN", &s.vpn, pending);
    let mut sso = item("SSO", &s.sso, pending);
    if !pending && !sso.ok() && !vpn.ok() {
        sso.waiting = Some("VPN".into());
    }
    // the first link above a tunnel that is down
    let upstream = || [&vpn, &sso].into_iter().find(|n| !n.ok() && !pending).map(|n| n.name.clone());
    let tunnel = |t: &crate::checks::Tunnel| {
        let st = if pending { St::Pending } else { tun_st(t) };
        Node {
            st,
            name: t.name.clone(),
            value: match t.st {
                _ if pending => "…",
                TunSt::Open => "open",
                TunSt::Reconnecting => "reconnecting",
                TunSt::Dropped => "dropped",
                TunSt::Closed => "closed",
            }
            .into(),
            detail: format!(":{}", t.port),
            waiting: if st == St::Ok || pending { None } else { upstream() },
            spark: Vec::new(),
        }
    };
    let db = |d: &DbCheck, feed: Option<&Node>| {
        let st = if pending { St::Pending } else { db_st(d) };
        let waiting = match feed {
            _ if st == St::Ok || pending || d.st == DbSt::NoPass => None,
            Some(t) if !t.ok() => Some(t.waiting.clone().unwrap_or_else(|| format!("tunnel {}", t.name))),
            _ => upstream(),
        };
        Node {
            st,
            name: d.label.into(),
            value: match d.st {
                _ if pending => "…".into(),
                DbSt::Ok => d.ms.map_or("ok".into(), |m| format!("{m} ms")),
                DbSt::NoPass => "no password".into(),
                DbSt::NoTunnel => "no tunnel".into(),
                DbSt::Fail => "no answer".into(),
            },
            detail: d.database.clone(),
            waiting,
            spark: hist.get(d.label).map(spark).unwrap_or_default(),
        }
    };
    let mut lanes: Vec<Lane> = Vec::new();
    for t in s.tunnels.iter().take(3) {
        let tn = tunnel(t);
        let d = s.dbs.iter().find(|d| d.port == t.port).map(|d| db(d, Some(&tn)));
        lanes.push(Lane { tunnel: Some(tn), db: d });
    }
    for d in s.dbs.iter().filter(|d| !s.tunnels.iter().any(|t| t.port == d.port)) {
        if lanes.len() < 3 {
            lanes.push(Lane { tunnel: None, db: Some(db(d, None)) });
        }
    }
    Graph { vpn, sso, lanes, gh: item("GitHub", &s.gh, pending) }
}

/// Drawing helpers over the 80×24 frame at `r`.
pub struct Pen<'a> {
    pub buf: &'a mut Buffer,
    pub r: Rect,
    pub pal: &'a Palette,
}

impl Pen<'_> {
    pub fn put(&mut self, dx: u16, dy: u16, t: &str, st: Style) {
        if dx < self.r.width.saturating_sub(1) && dy < self.r.height.saturating_sub(1) && dy > 0 {
            self.buf.set_stringn(self.r.x + dx, self.r.y + dy, t, (self.r.width - 1 - dx) as usize, st);
        }
    }
    fn fg(&self, c: ratatui::style::Color) -> Style {
        Style::new().fg(c)
    }
    pub fn stc(&self, st: St) -> Style {
        self.fg(match st {
            St::Ok => self.pal.ok,
            St::Warn => self.pal.warn,
            St::Fail => self.pal.fail,
            St::Pending => self.pal.muted,
        })
    }
    fn dim(&self) -> Style {
        self.fg(self.pal.dim)
    }
    fn muted(&self) -> Style {
        self.fg(self.pal.muted)
    }
    fn bold(&self, n: &Node) -> Style {
        if n.waiting.is_some() { self.dim() } else { self.fg(self.pal.fg).add_modifier(Modifier::BOLD) }
    }
    /// ● / ✕ / ◐ in the state's color; ○ dimmed when waiting on a link above
    fn mark(&self, n: &Node) -> (&'static str, Style) {
        if n.waiting.is_some() { ("○", self.dim()) } else { (sym(n.st), self.stc(n.st)) }
    }
    fn value(&self, n: &Node) -> Style {
        match () {
            _ if n.waiting.is_some() => self.dim().add_modifier(Modifier::ITALIC),
            _ if n.ok() => self.fg(self.pal.fg),
            _ => self.stc(n.st),
        }
    }
    /// an edge leaving `from`: lit when it is up, dim otherwise
    fn edge(&self, from: &Node) -> Style {
        if from.ok() { self.fg(self.pal.ok) } else { self.dim() }
    }
    fn mark_at(&mut self, x: u16, y: u16, n: &Node) {
        let (m, st) = self.mark(n);
        self.put(x, y, m, st);
    }
    fn spark_at(&mut self, x: u16, y: u16, n: &Node) {
        let ok = self.fg(self.pal.ok);
        let dim = self.dim();
        for (k, (c, up)) in n.spark.clone().into_iter().enumerate() {
            self.put(x + k as u16, y, &c.to_string(), if up { ok } else { dim });
        }
    }
    /// whether the cell holds a box-drawing border (so an edge can join it)
    fn is_border(&self, dx: u16, dy: u16) -> bool {
        let (x, y) = (self.r.x + dx, self.r.y + dy);
        self.buf.area.contains(ratatui::layout::Position { x, y }) && "─╰╯".contains(self.buf[(x, y)].symbol())
    }
    fn hline(&mut self, x0: u16, x1: u16, y: u16, c: &str, st: Style) {
        for x in x0..x1 {
            self.put(x, y, c, st);
        }
    }
    fn vline(&mut self, x: u16, y0: u16, y1: u16, c: &str, st: Style) {
        for y in y0..y1 {
            self.put(x, y, c, st);
        }
    }
}

/// Draws the tree from row 4; returns the first free row under it.
pub fn draw(p: &mut Pen, g: &Graph) -> u16 {
    // columns: each level is indented 4 from its parent; the edge leaves the parent's bottom border
    // two columns in (┬) and enters the child's left border (┤)
    const VPN_X: u16 = 2;
    const SSO_X: u16 = 6;
    const LANE_X: u16 = 10;
    const TUN_W: u16 = 21;
    const DB_X: u16 = LANE_X + TUN_W + 2;
    const RIGHT: u16 = 78;
    let mid = |y: u16| y + 1;

    let y_vpn = TOP;
    node_box(p, VPN_X, y_vpn, 34, "VPN", &g.vpn);
    // GitHub depends on none of the links: no edge, apart on the right
    node_box(p, 50, y_vpn, RIGHT - 50, "GitHub", &g.gh);

    let y_sso = y_vpn + BOX_H;
    node_box(p, SSO_X, y_sso, 34, "AWS SSO", &g.sso);
    child_edge(p, VPN_X + 2, y_vpn + 2, mid(y_sso), SSO_X, true, &g.vpn);

    let mut y = y_sso + BOX_H;
    if g.lanes.is_empty() {
        p.put(LANE_X, mid(y), "○ no tunnels or databases configured", p.dim());
        return y + BOX_H + 1;
    }
    let n = g.lanes.len();
    for (i, l) in g.lanes.iter().enumerate() {
        let last = i + 1 == n;
        match (&l.tunnel, &l.db) {
            (Some(t), d) => {
                node_box(p, LANE_X, y, TUN_W, &format!("tunnel {}", t.name), t);
                if let Some(d) = d {
                    // tunnel ├──┤ database
                    let e = p.edge(t);
                    p.put(LANE_X + TUN_W - 1, mid(y), "├", e);
                    p.put(LANE_X + TUN_W, mid(y), "──", e);
                    node_box(p, DB_X, y, RIGHT - DB_X, &d.name, d);
                    p.put(DB_X, mid(y), "┤", e);
                }
            }
            (None, Some(d)) => node_box(p, LANE_X, y, RIGHT - LANE_X, &d.name, d),
            (None, None) => {}
        }
        // drawn after the boxes so the ┤ lands on the child's border; siblings after the first
        // continue the line from the edge above
        let from_y = if i == 0 { y_sso + 2 } else { mid(y) - BOX_H };
        child_edge(p, SSO_X + 2, from_y, mid(y), LANE_X, last, &g.sso);
        y += BOX_H;
    }
    y
}

/// The tree edge from a parent box to a child box: │ down from `from_y` (the parent's bottom border,
/// which gets ┬, or the joint of the sibling above, which is already ├) to the child's middle row,
/// then ╰ (last child) or ├, ─, and ┤ on the child's left border.
fn child_edge(p: &mut Pen, x: u16, from_y: u16, to_y: u16, child_x: u16, last: bool, parent: &Node) {
    let e = p.edge(parent);
    if p.is_border(x, from_y) {
        p.put(x, from_y, "┬", e);
    }
    p.vline(x, from_y + 1, to_y, "│", e);
    p.put(x, to_y, if last { "╰" } else { "├" }, e);
    p.hline(x + 1, child_x, to_y, "─", e);
    p.put(child_x, to_y, "┤", e);
}

/// A 3-row box: the link's name in the top border, then the state, value and detail on one line
/// (and the latency sparkline at the right end, for a database).
fn node_box(p: &mut Pen, x: u16, y: u16, w: u16, title: &str, n: &Node) {
    if x + w > p.r.width || y + BOX_H > p.r.height {
        return;
    }
    let bc = match () {
        _ if n.waiting.is_some() => p.pal.dim,
        _ if n.ok() || n.st == St::Pending => p.pal.border,
        _ => p.stc(n.st).fg.unwrap_or(p.pal.border),
    };
    Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(Style::new().fg(bc))
        .title(Line::from(Span::styled(format!(" {title} "), p.bold(n))))
        .render(Rect { x: p.r.x + x, y: p.r.y + y, width: w, height: BOX_H }, p.buf);
    let cy = y + 1;
    let end = x + w - 2; // last inner column + 1
    p.mark_at(x + 2, cy, n);
    let val = n.value_text();
    let sw = n.spark.len() as u16;
    let room = end.saturating_sub(x + 4 + if sw > 0 { sw + 2 } else { 0 }) as usize;
    let val = cut(&val, room);
    p.put(x + 4, cy, &val, p.value(n));
    let used = val.chars().count();
    if n.waiting.is_none() && !n.detail.is_empty() && room > used + 4 {
        p.put(x + 4 + used as u16 + 2, cy, &cut(&n.detail, room - used - 2), p.muted());
    }
    if sw > 0 {
        p.spark_at(end - sw, cy, n);
    }
}
