//! wiipo-pulse — status panel for the Wiipo DEV access chain: VPN (FortiClient) → AWS SSO → SSM
//! tunnel (wiipo-tunnel) → databases (SQL Server, Postgres), plus GitHub.
//!
//! Runs inside a dtach session opened by herdr/plugins/workflow/pulse.sh (popup on prefix+ctrl+w,
//! or ctrl+a o p): `q` is dtach's detach key, so it never reaches the panel and only hides it; `Q`
//! quits. Every round writes `$TMPDIR/wiipo-pulse.XXXXXX/state` for herdr's bar
//! (herdr/scripts/pulse-status.sh). The panel opens no tunnels on its own, except reopening one that
//! dropped (its wiipo-tunnel loop died, e.g. when the SSO login expired) once VPN and SSO are back.
//!
//!   wiipo-pulse          the panel
//!   wiipo-pulse --once   one round: prints the state file and what the bar would show, then exits

mod chain;
mod checks;
mod cmd;
mod config;
mod events;
mod sc;
mod state;
mod theme;
mod ui;

use checks::{Checker, Snapshot, St, TunSt};
use events::{Ev, Events, Key, Waker};
use std::collections::HashMap;
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// Time between rounds: well under the bar's 60 s "stopped" limit.
const INTERVAL: Duration = Duration::from_secs(15);
/// A dropped tunnel is reopened at most once per this long.
const REOPEN_EVERY: Duration = Duration::from_secs(60);
const NOTICE_FOR: Duration = Duration::from_secs(20);

enum Msg {
    Started,
    Snap(Box<Snapshot>),
    /// a command started from the panel finished: show this and check again
    Done(String),
}

/// The channel to the main thread, plus the kick that wakes it out of kevent.
#[derive(Clone)]
struct Tx(mpsc::Sender<Msg>, Waker);

impl Tx {
    fn send(&self, m: Msg) -> bool {
        let ok = self.0.send(m).is_ok();
        self.1.wake();
        ok
    }
}

fn main() {
    match std::env::args().nth(1).as_deref() {
        None => {
            if let Err(e) = run() {
                // not eprintln!: it panics when stderr is a terminal that is gone
                use std::io::Write;
                let _ = writeln!(std::io::stderr(), "wiipo-pulse: {e}");
                std::process::exit(1);
            }
        }
        Some("--once") => once(),
        Some("-V" | "--version") => println!("wiipo-pulse {}", env!("CARGO_PKG_VERSION")),
        Some("-h" | "--help") => {
            println!("wiipo-pulse            status panel (q hides inside the herdr popup, Q quits)");
            println!("wiipo-pulse --once     one round: prints the state and the bar line");
        }
        Some(other) => {
            eprintln!("wiipo-pulse: unknown argument {other} (see --help)");
            std::process::exit(2);
        }
    }
}

fn once() {
    let s = Checker::new().round(true);
    print!("{}", state::render(&s.state()));
    println!("# bar: {}", ui::summary(&s).1);
    for (st, h) in ui::hints(&s) {
        println!("# {} {h}", ui::sym(st));
    }
}

struct App {
    snap: Snapshot,
    checking: bool,
    theme: String,
    notice: Option<(String, Instant)>,
    reopened: HashMap<String, Instant>,
    hist: ui::Hist,
}

impl App {
    fn notice(&mut self, s: impl Into<String>) {
        self.notice = Some((s.into(), Instant::now()));
    }
}

fn run() -> std::io::Result<()> {
    // SAFETY: isatty only inspects the fd
    if unsafe { libc::isatty(0) } != 1 {
        return Err(std::io::Error::other("needs a terminal (use --once for one round)"));
    }
    let mut events = Events::new(&config::theme_file())?;
    let sd = state::StateDir::create(&state::tmp_root())?;

    let (txc, rx) = mpsc::channel::<Msg>();
    let tx = Tx(txc, events.waker());
    let (kick, kicked) = mpsc::channel::<()>();
    let tx_checker = tx.clone();
    std::thread::spawn(move || {
        let mut c = Checker::new();
        let mut force = true;
        loop {
            if !tx_checker.send(Msg::Started) {
                break;
            }
            let s = c.round(force);
            if !tx_checker.send(Msg::Snap(Box::new(s))) {
                break;
            }
            // a kick (r, or a command that finished) rechecks every link; the timer may reuse SSO/GitHub
            force = match kicked.recv_timeout(INTERVAL) {
                Ok(()) => true,
                Err(mpsc::RecvTimeoutError::Timeout) => false,
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
            };
            while kicked.try_recv().is_ok() {}
        }
    });

    let mut term = ratatui::init();
    let mut app = App {
        snap: Snapshot::default(),
        checking: true,
        theme: theme::current(),
        notice: None,
        reopened: HashMap::new(),
        hist: ui::Hist::new(),
    };
    // The screen is drawn only when something it shows changed: a round, a key, a resize, the theme,
    // a notice appearing or expiring. In between the thread sleeps in kevent.
    let res = (|| -> std::io::Result<()> {
        let mut dirty = true;
        loop {
            while let Ok(m) = rx.try_recv() {
                dirty = true;
                match m {
                    Msg::Started => app.checking = true,
                    Msg::Snap(s) => {
                        app.checking = false;
                        let _ = sd.write(&s.state());
                        reopen_dropped(&s, &mut app, &tx);
                        ui::push_hist(&mut app.hist, &s);
                        app.snap = *s;
                    }
                    Msg::Done(text) => {
                        app.notice(text);
                        let _ = kick.send(());
                    }
                }
            }
            if app.notice.as_ref().is_some_and(|(_, t)| t.elapsed() >= NOTICE_FOR) {
                app.notice = None;
                dirty = true;
            }
            if dirty {
                let view = ui::View {
                    snap: &app.snap,
                    checking: app.checking,
                    pal: theme::palette(&app.theme),
                    notice: app.notice.as_ref().map(|(s, _)| s.as_str()),
                    hist: &app.hist,
                };
                term.draw(|f| ui::draw(f, &view))?;
                dirty = false;
            }

            // the only timeout: a notice to take down
            let timeout = app.notice.as_ref().map(|(_, t)| NOTICE_FOR.saturating_sub(t.elapsed()));
            for ev in events.wait(timeout)? {
                match ev {
                    Ev::Quit => return Ok(()),
                    Ev::Wake => {}
                    // a resize, or dtach reattaching (SIGWINCH): the new screen is blank, so repaint all of it
                    Ev::Resize => {
                        term.autoresize()?;
                        term.clear()?;
                        dirty = true;
                    }
                    Ev::Theme => {
                        let t = theme::current();
                        dirty |= t != app.theme;
                        app.theme = t;
                    }
                    Ev::Input(bytes) => {
                        for k in events::keys(&bytes) {
                            dirty = true;
                            match k {
                                Key::Quit => return Ok(()),
                                // dtach's attach after `-r winch` redraws through SIGWINCH; ctrl+l forces it
                                Key::Redraw => term.clear()?,
                                Key::Hide => app.notice("q hides the panel inside the herdr popup; Q quits"),
                                Key::Check => {
                                    let _ = kick.send(());
                                }
                                Key::Tunnels => {
                                    start(&tx, "wiipo-tunnel", &["up", "all"], "wiipo-tunnel up all");
                                    app.notice("opening the tunnels (wiipo-tunnel up all)…");
                                }
                                Key::Login => {
                                    let p = app.snap.profile.clone();
                                    let p = if p.is_empty() { "dev".to_string() } else { p };
                                    start(&tx, "aws", &["sso", "login", "--profile", &p], "aws sso login");
                                    app.notice("aws sso login: approve it in the browser");
                                }
                            }
                        }
                    }
                }
            }
        }
    })();
    // The state dir goes first: when the terminal is gone (dtach killed, window closed) restoring it
    // fails with EIO, and ratatui::restore reports that with eprintln!, which panics on a dead stderr.
    drop(sd);
    let _ = ratatui::try_restore();
    // the checker thread may be in the middle of a round: no need to wait for it
    res.map(|_| std::process::exit(0))
}

/// Runs a command from the panel in its own session; when it ends, the panel checks again.
fn start(tx: &Tx, prog: &str, args: &[&str], what: &str) {
    let tx = tx.clone();
    let what = what.to_string();
    match cmd::spawn_detached(prog, args) {
        Ok(mut child) => {
            std::thread::spawn(move || {
                let ok = child.wait().is_ok_and(|s| s.success());
                tx.send(Msg::Done(format!("{what}: {}", if ok { "done" } else { "failed" })));
            });
        }
        Err(e) => {
            tx.send(Msg::Done(format!("{what}: {e}")));
        }
    }
}

/// A tunnel whose wiipo-tunnel loop died (pid file left behind) is reopened once VPN and SSO are
/// ok, at most once a minute. Tunnels closed on purpose (no pid file) are left alone.
fn reopen_dropped(s: &Snapshot, app: &mut App, tx: &Tx) {
    if s.vpn.st != St::Ok || s.sso.st != St::Ok {
        return;
    }
    for t in s.tunnels.iter().filter(|t| t.st == TunSt::Dropped) {
        if app.reopened.get(&t.name).is_some_and(|at| at.elapsed() < REOPEN_EVERY) {
            continue;
        }
        app.reopened.insert(t.name.clone(), Instant::now());
        start(tx, "wiipo-tunnel", &["up", &t.name], &format!("reopen tunnel {}", t.name));
        app.notice(format!("tunnel {} dropped: reopening (wiipo-tunnel up {})", t.name, t.name));
    }
}
