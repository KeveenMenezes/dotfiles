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
mod state;
mod theme;
mod ui;

use checks::{Checker, Snapshot, St, TunSt};
use crossterm::event::{self, Event, KeyCode, KeyEventKind, KeyModifiers};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// Time between rounds: well under the bar's 60 s "stopped" limit.
const INTERVAL: Duration = Duration::from_secs(15);
/// A dropped tunnel is reopened at most once per this long.
const REOPEN_EVERY: Duration = Duration::from_secs(60);
const NOTICE_FOR: Duration = Duration::from_secs(20);

static STOP: AtomicBool = AtomicBool::new(false);

extern "C" fn on_signal(_: libc::c_int) {
    STOP.store(true, Ordering::SeqCst);
}

enum Msg {
    Started,
    Snap(Box<Snapshot>),
    /// a command started from the panel finished: show this and check again
    Done(String),
}

fn main() {
    match std::env::args().nth(1).as_deref() {
        None => {
            if let Err(e) = run() {
                eprintln!("wiipo-pulse: {e}");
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
    next_at: Option<Instant>,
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
    // dtach dying (SIGHUP) or a kill (SIGTERM): leave the loop and clean up the state dir
    // SAFETY: the handler only stores to an atomic
    unsafe {
        libc::signal(libc::SIGTERM, on_signal as *const () as libc::sighandler_t);
        libc::signal(libc::SIGHUP, on_signal as *const () as libc::sighandler_t);
    }
    let sd = state::StateDir::create(&state::tmp_root())?;

    let (tx, rx) = mpsc::channel::<Msg>();
    let (kick, kicked) = mpsc::channel::<()>();
    let tx_checker = tx.clone();
    std::thread::spawn(move || {
        let mut c = Checker::new();
        let mut force = true;
        loop {
            if tx_checker.send(Msg::Started).is_err() {
                break;
            }
            let s = c.round(force);
            if tx_checker.send(Msg::Snap(Box::new(s))).is_err() {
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
        next_at: None,
        notice: None,
        reopened: HashMap::new(),
        hist: ui::Hist::new(),
    };
    let mut theme_read = Instant::now();
    let res = (|| -> std::io::Result<()> {
        while !STOP.load(Ordering::SeqCst) {
            while let Ok(m) = rx.try_recv() {
                match m {
                    Msg::Started => app.checking = true,
                    Msg::Snap(s) => {
                        app.checking = false;
                        app.next_at = Some(Instant::now() + INTERVAL);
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
            // the theme file is reread every second: `theme` switches show up live
            if theme_read.elapsed() >= Duration::from_secs(1) {
                app.theme = theme::current();
                theme_read = Instant::now();
            }
            if app.notice.as_ref().is_some_and(|(_, t)| t.elapsed() > NOTICE_FOR) {
                app.notice = None;
            }
            let view = ui::View {
                snap: &app.snap,
                checking: app.checking,
                pal: theme::palette(&app.theme),
                next_in: app.next_at.map(|t| t.saturating_duration_since(Instant::now())),
                notice: app.notice.as_ref().map(|(s, _)| s.as_str()),
                hist: &app.hist,
            };
            term.draw(|f| ui::draw(f, &view))?;

            // the spinner needs 4 frames a second while checking; otherwise only the countdown moves
            if !event::poll(Duration::from_millis(if app.checking { 250 } else { 1000 }))? {
                continue;
            }
            match event::read()? {
                Event::Key(k) if k.kind == KeyEventKind::Press => {
                    let ctrl = k.modifiers.contains(KeyModifiers::CONTROL);
                    match k.code {
                        KeyCode::Char('Q') => break,
                        KeyCode::Char('c') if ctrl => break,
                        // dtach's attach after `-r winch` redraws through SIGWINCH; ctrl+l forces it
                        KeyCode::Char('l') if ctrl => term.clear()?,
                        KeyCode::Char('q') => app.notice("q hides the panel inside the herdr popup; Q quits"),
                        KeyCode::Char('r') => {
                            let _ = kick.send(());
                        }
                        KeyCode::Char('t') => {
                            start(&tx, "wiipo-tunnel", &["up", "all"], "wiipo-tunnel up all");
                            app.notice("opening the tunnels (wiipo-tunnel up all)…");
                        }
                        KeyCode::Char('l') => {
                            let p = app.snap.profile.clone();
                            let p = if p.is_empty() { "dev".to_string() } else { p };
                            start(&tx, "aws", &["sso", "login", "--profile", &p], "aws sso login");
                            app.notice("aws sso login: approve it in the browser");
                        }
                        _ => {}
                    }
                }
                // a resize, or dtach reattaching (SIGWINCH): the new screen is blank, so repaint all of it
                Event::Resize(..) => term.clear()?,
                _ => {}
            }
        }
        Ok(())
    })();
    ratatui::restore();
    drop(sd);
    // the checker thread may be in the middle of a round: no need to wait for it
    res.map(|_| std::process::exit(0))
}

/// Runs a command from the panel in its own session; when it ends, the panel checks again.
fn start(tx: &mpsc::Sender<Msg>, prog: &str, args: &[&str], what: &str) {
    let tx = tx.clone();
    let what = what.to_string();
    match cmd::spawn_detached(prog, args) {
        Ok(mut child) => {
            std::thread::spawn(move || {
                let ok = child.wait().is_ok_and(|s| s.success());
                let _ = tx.send(Msg::Done(format!("{what}: {}", if ok { "done" } else { "failed" })));
            });
        }
        Err(e) => {
            let _ = tx.send(Msg::Done(format!("{what}: {e}")));
        }
    }
}

/// A tunnel whose wiipo-tunnel loop died (pid file left behind) is reopened once VPN and SSO are
/// ok, at most once a minute. Tunnels closed on purpose (no pid file) are left alone.
fn reopen_dropped(s: &Snapshot, app: &mut App, tx: &mpsc::Sender<Msg>) {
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
