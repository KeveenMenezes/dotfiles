//! One check per link of the chain VPN → SSO → tunnel → database, plus GitHub. A full round runs
//! the independent links in parallel and takes a few seconds at most (every step has a timeout).

use crate::cmd::{self, first_line};
use crate::config::{self, Db, Provider, TunnelLine, Vpn};
use std::path::Path;
use std::time::{Duration, Instant, SystemTime};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum St {
    #[default]
    Pending,
    Ok,
    Warn,
    Fail,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Item {
    pub st: St,
    /// short status, fits a 12-column box ("connected", "expired")
    pub text: String,
    /// one more line for the box ("FortiClient", "profile dev")
    pub sub: String,
}

impl Item {
    fn new(st: St, text: impl Into<String>, sub: impl Into<String>) -> Self {
        Item { st, text: text.into(), sub: sub.into() }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TunSt {
    Open,
    /// the wiipo-tunnel loop is alive but the port is not open yet (it reconnects on its own)
    Reconnecting,
    /// the pid file is there but the process died (e.g. it quit when the SSO login expired)
    Dropped,
    /// not running (never opened, or closed with wiipo-tunnel down)
    Closed,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Tunnel {
    pub name: String,
    pub port: u16,
    pub st: TunSt,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DbSt {
    Ok,
    NoPass,
    /// the tunnel to it is not open: not even tried
    NoTunnel,
    Fail,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DbCheck {
    pub label: &'static str,
    pub database: String,
    pub port: u16,
    pub st: DbSt,
    pub ms: Option<u64>,
    /// error text, or the Keychain account name when there is no password
    pub detail: String,
}

#[derive(Clone, Debug, Default)]
pub struct Snapshot {
    pub at: Option<SystemTime>,
    pub took: Duration,
    pub profile: String,
    pub vpn: Item,
    pub sso: Item,
    /// summary of the tunnels; the details are in `tunnels`
    pub tun: Item,
    pub tunnels: Vec<Tunnel>,
    pub dbs: Vec<DbCheck>,
    pub gh: Item,
}

impl Snapshot {
    /// The database the bar reports on: the SQL Server one (the main DEV database), else the first.
    pub fn main_db(&self) -> Option<&DbCheck> {
        self.dbs.iter().find(|d| d.label == "SQL Server").or(self.dbs.first())
    }

    /// The tunnel that leads to the main database (same local port).
    pub fn main_tunnel(&self) -> Option<&Tunnel> {
        let port = self.main_db()?.port;
        self.tunnels.iter().find(|t| t.port == port)
    }

    /// `key=value` pairs of the state file read by herdr/scripts/pulse-status.sh.
    pub fn state(&self) -> Vec<(&'static str, String)> {
        let ok = |i: &Item, bad: &str| if i.st == St::Ok { "ok".to_string() } else { bad.to_string() };
        let tun = match (self.main_tunnel(), self.tunnels.is_empty()) {
            (Some(t), _) => if t.st == TunSt::Open { "ok" } else { "closed" },
            (None, false) => if self.tunnels.iter().all(|t| t.st == TunSt::Open) { "ok" } else { "closed" },
            (None, true) => "closed",
        };
        let (db, ms) = match self.main_db() {
            Some(d) => (
                match d.st {
                    DbSt::Ok => "ok",
                    DbSt::NoPass => "nopass",
                    DbSt::NoTunnel | DbSt::Fail => "fail",
                },
                d.ms.map(|m| m.to_string()).unwrap_or_default(),
            ),
            None => ("fail", String::new()),
        };
        let secs = self.at.and_then(|t| t.duration_since(SystemTime::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs());
        vec![
            ("last_check", secs.to_string()),
            ("vpn_state", ok(&self.vpn, "off")),
            ("sso_state", ok(&self.sso, "expired")),
            ("tun_state", tun.to_string()),
            ("db_state", db.to_string()),
            ("gh_state", ok(&self.gh, "fail")),
            ("db_ms", ms),
        ]
    }
}

/// AWS SSO and GitHub while ok are rechecked only this often: `aws sts` is a Python start (~0.25 s of
/// CPU) and both go over the internet; a manual check (`r`, after a login) or a failure rechecks at once.
pub const SLOW_EVERY: Duration = Duration::from_secs(60);

pub struct Checker {
    rt: tokio::runtime::Runtime,
    /// last SSO and GitHub results and when they were taken
    slow: Option<(Instant, Item, Item)>,
}

impl Checker {
    pub fn new() -> Self {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().expect("tokio runtime");
        Checker { rt, slow: None }
    }

    /// Whether SSO and GitHub must run this round.
    fn slow_due(&self, force: bool) -> bool {
        match &self.slow {
            Some((at, sso, gh)) => force || at.elapsed() >= SLOW_EVERY || sso.st != St::Ok || gh.st != St::Ok,
            None => true,
        }
    }

    /// One round; `force` (a manual check) reruns every link, otherwise SSO and GitHub may come
    /// from the last round (see [`SLOW_EVERY`]).
    pub fn round(&mut self, force: bool) -> Snapshot {
        let start = Instant::now();
        let profile = std::fs::read_to_string(config::tunnel_config())
            .ok()
            .and_then(|t| config::tunnel_profile(&t))
            .unwrap_or_else(|| "dev".into());
        let dbs_cfg = std::fs::read_to_string(config::lazysql_config())
            .map(|t| config::parse_lazysql(&t))
            .unwrap_or_default();
        // the tunnels first (~40 ms): a dropped one is reopened only on a fresh SSO "ok" (wiipo-tunnel
        // up would otherwise open the browser for a login that expired since the cached check)
        let (tun, tunnels) = check_tunnels(&config::tunnel_state_dir());
        let fresh = self.slow_due(force) || tunnels.iter().any(|t| t.st == TunSt::Dropped);
        let (vpn, sso, gh) = std::thread::scope(|s| {
            let vpn = s.spawn(check_vpn);
            let (sso, gh) = match (&self.slow, fresh) {
                (Some((_, sso, gh)), false) => (sso.clone(), gh.clone()),
                _ => {
                    let gh = s.spawn(check_gh);
                    (check_sso(&profile), gh.join().unwrap_or_default())
                }
            };
            (vpn.join().unwrap_or_default(), sso, gh)
        });
        if fresh {
            self.slow = Some((Instant::now(), sso.clone(), gh.clone()));
        }
        // the databases are checked concurrently, each in its own task (owned copies: tasks are 'static)
        let dbs = self.rt.block_on(async {
            let handles: Vec<_> = dbs_cfg
                .into_iter()
                .map(|db| {
                    let t = tunnels.clone();
                    tokio::spawn(async move { check_db(&db, &t).await })
                })
                .collect();
            let mut out = Vec::with_capacity(handles.len());
            for h in handles {
                if let Ok(r) = h.await {
                    out.push(r);
                }
            }
            out
        });
        Snapshot { at: Some(SystemTime::now()), took: start.elapsed(), profile, vpn, sso, tun, tunnels, dbs, gh }
    }
}

fn check_vpn() -> Item {
    match cmd::run("scutil", &["--nc", "list"], Duration::from_secs(3)) {
        Ok(o) => match config::parse_scutil(&o.stdout) {
            Vpn::Connected => Item::new(St::Ok, "connected", "FortiClient"),
            Vpn::Connecting => Item::new(St::Warn, "connecting", "FortiClient"),
            Vpn::Disconnected => Item::new(St::Fail, "off", "FortiClient"),
            Vpn::Missing => Item::new(St::Fail, "no service", "FortiClient?"),
        },
        Err(e) => Item::new(St::Fail, "unknown", cmd::cut(&e, 12)),
    }
}

fn check_sso(profile: &str) -> Item {
    let r = cmd::run(
        "aws",
        &["sts", "get-caller-identity", "--profile", profile, "--query", "Arn", "--output", "text"],
        Duration::from_secs(10),
    );
    match r {
        Ok(o) if o.ok => {
            // arn:aws:sts::123:assumed-role/AWSReservedSSO_Dev_abc123/user → Dev
            let role = o.stdout.trim().split('/').nth(1).unwrap_or("").trim_start_matches("AWSReservedSSO_");
            let role = role.rsplit_once('_').map_or(role, |(r, _)| r);
            Item::new(St::Ok, "valid", format!("{profile} {role}").trim().to_string())
        }
        Ok(_) => Item::new(St::Fail, "expired", format!("profile {profile}")),
        Err(e) => Item::new(St::Fail, "unknown", cmd::cut(&e, 12)),
    }
}

fn check_gh() -> Item {
    match cmd::run("gh", &["api", "user", "--jq", ".login"], Duration::from_secs(8)) {
        Ok(o) if o.ok => Item::new(St::Ok, "ok", o.stdout.trim()),
        Ok(o) => Item::new(St::Fail, "no access", first_line(&o.stderr, 40)),
        Err(e) => Item::new(St::Fail, "no access", e),
    }
}

fn check_tunnels(state_dir: &Path) -> (Item, Vec<Tunnel>) {
    let out = match cmd::run("wiipo-tunnel", &["status"], Duration::from_secs(8)) {
        Ok(o) => o.stdout,
        Err(e) => return (Item::new(St::Fail, "unknown", cmd::cut(&e, 14)), vec![]),
    };
    let tunnels: Vec<Tunnel> = config::parse_tunnel_status(&out)
        .into_iter()
        .map(|TunnelLine { name, open, port }| {
            let st = if open { TunSt::Open } else { pid_state(&state_dir.join(format!("{name}.pid"))) };
            Tunnel { name, port, st }
        })
        .collect();
    let item = if tunnels.is_empty() {
        Item::new(St::Fail, "none", "wiipo-tunnel config?")
    } else if tunnels.iter().all(|t| t.st == TunSt::Open) {
        Item::new(St::Ok, "open", "")
    } else if tunnels.iter().any(|t| t.st == TunSt::Open) {
        Item::new(St::Warn, "partial", "")
    } else {
        Item::new(St::Fail, "closed", "")
    };
    (item, tunnels)
}

/// A closed port with a pid file: alive = reconnecting, dead = dropped. No pid file = closed on purpose.
fn pid_state(pidfile: &Path) -> TunSt {
    let Ok(text) = std::fs::read_to_string(pidfile) else { return TunSt::Closed };
    match text.trim().parse::<i32>() {
        Ok(pid) if pid > 0 && alive(pid) => TunSt::Reconnecting,
        _ => TunSt::Dropped,
    }
}

pub fn alive(pid: i32) -> bool {
    // SAFETY: signal 0 only checks that the process exists
    unsafe { libc::kill(pid, 0) == 0 || std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM) }
}

/// The database password: an env var with the placeholder's name (direnv, like lazysql-kc), else the
/// Keychain (service "lazysql"). The value is only ever handed to the database driver.
fn password(db: &Db) -> Option<String> {
    if let Some(p) = &db.password {
        return Some(p.clone());
    }
    let name = db.secret.as_deref()?;
    if let Ok(v) = std::env::var(name)
        && !v.is_empty() {
            return Some(v);
        }
    let o = cmd::run("security", &["find-generic-password", "-s", "lazysql", "-a", name, "-w"], Duration::from_secs(5)).ok()?;
    let v = o.stdout.trim_end_matches('\n').to_string();
    (o.ok && !v.is_empty()).then_some(v)
}

async fn check_db(db: &Db, tunnels: &[Tunnel]) -> DbCheck {
    let mut r = DbCheck {
        label: db.label(),
        database: db.database.clone(),
        port: db.port,
        st: DbSt::Fail,
        ms: None,
        detail: String::new(),
    };
    if let Some(t) = tunnels.iter().find(|t| t.port == db.port)
        && t.st != TunSt::Open {
            r.st = DbSt::NoTunnel;
            r.detail = format!("tunnel {} not open", t.name);
            return r;
        }
    let Some(pw) = password(db) else {
        r.st = DbSt::NoPass;
        r.detail = db.secret.clone().unwrap_or_default();
        return r;
    };
    let res = tokio::time::timeout(Duration::from_secs(10), async {
        match db.provider {
            Provider::SqlServer => ping_sqlserver(db, &pw).await,
            Provider::Postgres => ping_postgres(db, &pw).await,
        }
    })
    .await;
    match res {
        Ok(Ok(ms)) => {
            r.st = DbSt::Ok;
            r.ms = Some(ms);
        }
        Ok(Err(e)) => r.detail = first_line(&e, 60),
        Err(_) => r.detail = "no answer in 10 s".into(),
    }
    r
}

/// Connects, then times one `SELECT 1` round trip (the number the bar shows).
async fn ping_sqlserver(db: &Db, pw: &str) -> Result<u64, String> {
    use tiberius::{AuthMethod, Client, Config, EncryptionLevel};
    use tokio_util::compat::TokioAsyncWriteCompatExt;
    let mut cfg = Config::new();
    cfg.host(&db.host);
    cfg.port(db.port);
    cfg.database(&db.database);
    cfg.application_name("wiipo-pulse");
    cfg.authentication(AuthMethod::sql_server(&db.user, pw));
    cfg.encryption(if db.encrypt { EncryptionLevel::Required } else { EncryptionLevel::Off });
    if db.trust_cert {
        cfg.trust_cert();
    }
    let tcp = tokio::net::TcpStream::connect((db.host.as_str(), db.port)).await.map_err(|e| e.to_string())?;
    tcp.set_nodelay(true).ok();
    let mut client = Client::connect(cfg, tcp.compat_write()).await.map_err(|e| e.to_string())?;
    let t = Instant::now();
    client
        .simple_query("SELECT 1")
        .await
        .map_err(|e| e.to_string())?
        .into_row()
        .await
        .map_err(|e| e.to_string())?;
    let ms = t.elapsed().as_millis() as u64;
    let _ = client.close().await;
    Ok(ms)
}

async fn ping_postgres(db: &Db, pw: &str) -> Result<u64, String> {
    use tokio_postgres::config::SslMode;
    let mut cfg = tokio_postgres::Config::new();
    cfg.host(&db.host)
        .port(db.port)
        .user(&db.user)
        .password(pw)
        .dbname(&db.database)
        .application_name("wiipo-pulse")
        .connect_timeout(Duration::from_secs(8))
        .ssl_mode(if db.encrypt { SslMode::Require } else { SslMode::Disable });
    let tls = native_tls::TlsConnector::builder()
        .danger_accept_invalid_certs(db.trust_cert)
        .danger_accept_invalid_hostnames(db.trust_cert)
        .build()
        .map_err(|e| e.to_string())?;
    let (client, conn) = cfg.connect(postgres_native_tls::MakeTlsConnector::new(tls)).await.map_err(|e| pg_err(&e))?;
    let conn = tokio::spawn(conn);
    let t = Instant::now();
    client.simple_query("SELECT 1").await.map_err(|e| pg_err(&e))?;
    let ms = t.elapsed().as_millis() as u64;
    drop(client);
    let _ = conn.await;
    Ok(ms)
}

/// tokio-postgres puts the server's message in the source error ("password authentication failed…").
fn pg_err(e: &tokio_postgres::Error) -> String {
    use std::error::Error;
    match e.source() {
        Some(s) => s.to_string(),
        None => e.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sso_and_github_are_reused_only_while_ok_and_recent() {
        let ok = Item { st: St::Ok, ..Default::default() };
        let mut c = Checker::new();
        assert!(c.slow_due(false), "first round");
        c.slow = Some((Instant::now(), ok.clone(), ok.clone()));
        assert!(!c.slow_due(false));
        assert!(c.slow_due(true), "a manual check reruns them");
        c.slow = Some((Instant::now(), Item { st: St::Fail, ..Default::default() }, ok.clone()));
        assert!(c.slow_due(false), "a failure is rechecked every round");
        c.slow = Some((Instant::now() - SLOW_EVERY, ok.clone(), ok));
        assert!(c.slow_due(false), "stale");
    }

    fn snap(vpn: St, sso: St, tun: TunSt, db: DbSt, gh: St) -> Snapshot {
        Snapshot {
            at: Some(SystemTime::UNIX_EPOCH + Duration::from_secs(1_700_000_000)),
            vpn: Item::new(vpn, "", ""),
            sso: Item::new(sso, "", ""),
            gh: Item::new(gh, "", ""),
            tunnels: vec![
                Tunnel { name: "sql".into(), port: 14330, st: tun },
                Tunnel { name: "pg".into(), port: 15432, st: TunSt::Closed },
            ],
            dbs: vec![
                DbCheck { label: "SQL Server", database: "x".into(), port: 14330, st: db, ms: Some(42), detail: "".into() },
                DbCheck { label: "Postgres", database: "y".into(), port: 15432, st: DbSt::NoTunnel, ms: None, detail: "".into() },
            ],
            ..Default::default()
        }
    }

    fn get<'a>(kv: &'a [(&str, String)], k: &str) -> &'a str {
        kv.iter().find(|(a, _)| *a == k).map(|(_, v)| v.as_str()).unwrap()
    }

    #[test]
    fn state_follows_the_main_database() {
        let kv = snap(St::Ok, St::Ok, TunSt::Open, DbSt::Ok, St::Ok).state();
        assert_eq!(get(&kv, "last_check"), "1700000000");
        assert_eq!(get(&kv, "tun_state"), "ok"); // pg closed does not count: the bar follows SQL Server
        assert_eq!(get(&kv, "db_state"), "ok");
        assert_eq!(get(&kv, "db_ms"), "42");
        let kv = snap(St::Fail, St::Fail, TunSt::Dropped, DbSt::NoTunnel, St::Fail).state();
        assert_eq!(
            kv.iter().map(|(_, v)| v.as_str()).collect::<Vec<_>>()[1..6],
            ["off", "expired", "closed", "fail", "fail"]
        );
        assert_eq!(get(&snap(St::Ok, St::Ok, TunSt::Open, DbSt::NoPass, St::Ok).state(), "db_state"), "nopass");
    }

    #[test]
    fn pid_states() {
        let d = tempfile::tempdir().unwrap();
        assert_eq!(pid_state(&d.path().join("none.pid")), TunSt::Closed);
        std::fs::write(d.path().join("me.pid"), std::process::id().to_string()).unwrap();
        assert_eq!(pid_state(&d.path().join("me.pid")), TunSt::Reconnecting);
        std::fs::write(d.path().join("dead.pid"), "999999").unwrap();
        assert_eq!(pid_state(&d.path().join("dead.pid")), TunSt::Dropped);
    }

    #[test]
    fn closed_tunnel_skips_the_database() {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        let db = &config::parse_lazysql(
            "[[database]]\nProvider = 'postgres'\nURL = 'postgres://u:${env:NOPE_X}@127.0.0.1:15432/p'\n",
        )[0];
        let t = [Tunnel { name: "pg".into(), port: 15432, st: TunSt::Closed }];
        let r = rt.block_on(check_db(db, &t));
        assert_eq!(r.st, DbSt::NoTunnel);
    }
}
