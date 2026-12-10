//! One check per link of the chain VPN → SSO → tunnel → database, plus GitHub. A round is meant to be
//! cheap enough to run every 15 s forever: a SystemConfiguration call for the VPN, two TCP probes on localhost, a few small file
//! reads and one `SELECT 1` per database over a connection kept open. `aws` and `gh` run only when their
//! last answer is stale (see the constants below). Every step has a timeout.

use crate::cmd::{self, first_line};
use crate::sc;
use crate::config::{self, Db, Provider, Vpn};
use std::collections::HashMap;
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

/// How long results that need a process or the internet are reused (a manual check, `r` or a login
/// finishing, reruns everything). A round is otherwise a SystemConfiguration call, file reads, local TCP probes and one
/// `SELECT 1` per database over a connection kept open.
const SSO_OK_REUSE: Duration = Duration::from_secs(300);
const GH_OK_REUSE: Duration = Duration::from_secs(600);
/// a failed `aws sts` / `gh api` is retried this often (not every round: aws is ~0.25 s of CPU)
const RETRY_FAILED: Duration = Duration::from_secs(60);
/// an SSO token that expires within this is treated as expired (the CLI refreshes it 15 min early)
const TOKEN_MARGIN: i64 = 60;
/// the FortiClient service IDs are looked up again (one `scutil --nc list`) this often
const VPN_IDS_EVERY: Duration = Duration::from_secs(600);
const PING_TIMEOUT: Duration = Duration::from_secs(4);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);

/// An open database connection, kept between rounds: each round is one `SELECT 1` on it, with no
/// TCP, TLS or login handshake (which cost more than everything else in a round put together).
enum Conn {
    Mssql(Box<tiberius::Client<tokio_util::compat::Compat<tokio::net::TcpStream>>>),
    Pg(tokio_postgres::Client),
}

impl Conn {
    /// Times one `SELECT 1` round trip (the number the bar shows).
    async fn ping(&mut self) -> Result<u64, String> {
        let t = Instant::now();
        match self {
            Conn::Mssql(c) => {
                c.simple_query("SELECT 1")
                    .await
                    .map_err(|e| e.to_string())?
                    .into_row()
                    .await
                    .map_err(|e| e.to_string())?;
            }
            Conn::Pg(c) => {
                if c.is_closed() {
                    return Err("connection closed".into());
                }
                c.simple_query("SELECT 1").await.map_err(|e| pg_err(&e))?;
            }
        }
        Ok(t.elapsed().as_millis() as u64)
    }
}

pub struct Checker {
    rt: tokio::runtime::Runtime,
    /// FortiClient's VPN service IDs, from the last `scutil --nc list`
    vpn_ids: Option<(Instant, Vec<String>)>,
    /// last `aws sts` and `gh api` results and when they were taken
    sso: Option<(Instant, Item)>,
    gh: Option<(Instant, Item)>,
    /// open connections, by database (see [`db_key`])
    conns: HashMap<String, Conn>,
    /// passwords read from the Keychain, by account: read again only after a failed login
    passwords: HashMap<String, String>,
}

impl Checker {
    pub fn new() -> Self {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().expect("tokio runtime");
        Checker { rt, vpn_ids: None, sso: None, gh: None, conns: HashMap::new(), passwords: HashMap::new() }
    }

    /// One round; `force` (a manual check, or a command from the panel that finished) reruns `aws sts`
    /// and `gh api` instead of reusing a recent answer.
    pub fn round(&mut self, force: bool) -> Snapshot {
        let start = Instant::now();
        let tcfg = std::fs::read_to_string(config::tunnel_config()).map(|t| config::parse_tunnel_config(&t)).unwrap_or_default();
        let profile = tcfg.profile.clone().unwrap_or_else(|| "dev".into());
        let dbs_cfg = std::fs::read_to_string(config::lazysql_config()).map(|t| config::parse_lazysql(&t)).unwrap_or_default();
        let (tun, tunnels) = check_tunnels(&tcfg, &config::tunnel_state_dir());

        let sso_due = self.sso_cached(&profile, force);
        let gh_due = reuse(&self.gh, force, GH_OK_REUSE);
        // aws and gh, when due, run side by side with the VPN check; in a quiet round none of them run
        let (vpn, sso, gh) = std::thread::scope(|s| {
            let gh = gh_due.is_none().then(|| s.spawn(check_gh));
            let sso = sso_due.is_none().then(|| s.spawn(|| check_sso(&profile)));
            let vpn = self.check_vpn();
            (vpn, sso.map(|h| h.join().unwrap_or_default()), gh.map(|h| h.join().unwrap_or_default()))
        });
        let sso = sso.map_or_else(|| sso_due.unwrap_or_default(), |i| self.keep_sso(i));
        let gh = gh.map_or_else(|| gh_due.unwrap_or_default(), |i| {
            self.gh = Some((Instant::now(), i.clone()));
            i
        });

        let dbs = self.check_dbs(dbs_cfg, &tunnels);
        Snapshot { at: Some(SystemTime::now()), took: start.elapsed(), profile, vpn, sso, tun, tunnels, dbs, gh }
    }

    /// The VPN: FortiClient's services asked straight through SystemConfiguration (see sc.rs); their
    /// IDs come from `scutil --nc list`, run again every [`VPN_IDS_EVERY`] or when an ID goes stale.
    fn check_vpn(&mut self) -> Item {
        let fresh = self.vpn_ids.as_ref().is_some_and(|(at, ids)| at.elapsed() < VPN_IDS_EVERY && !ids.is_empty());
        if fresh {
            let ids = &self.vpn_ids.as_ref().expect("checked").1;
            let sts: Vec<sc::Status> = ids.iter().map(|id| sc::status(id)).collect();
            if !sts.contains(&sc::Status::Invalid) {
                let has = |s: sc::Status| sts.contains(&s);
                let v = if has(sc::Status::Connected) {
                    Vpn::Connected
                } else if has(sc::Status::Connecting) || has(sc::Status::Disconnecting) {
                    Vpn::Connecting
                } else {
                    Vpn::Disconnected
                };
                return vpn_item(v);
            }
        }
        match cmd::run("scutil", &["--nc", "list"], Duration::from_secs(3)) {
            Ok(o) => {
                self.vpn_ids = Some((Instant::now(), config::parse_scutil_ids(&o.stdout)));
                vpn_item(config::parse_scutil(&o.stdout))
            }
            Err(e) => {
                self.vpn_ids = None;
                Item::new(St::Fail, "unknown", cmd::cut(&e, 12))
            }
        }
    }

    fn keep_sso(&mut self, i: Item) -> Item {
        self.sso = Some((Instant::now(), i.clone()));
        i
    }

    /// The SSO answer without running `aws`, when there is one: a recent failure (unless the token
    /// cache changed since: a login elsewhere), a valid token in the AWS CLI cache, or a recent `aws sts`
    /// ok. None = run `aws sts get-caller-identity` (it also refreshes an expired token when it can).
    fn sso_cached(&self, profile: &str, force: bool) -> Option<Item> {
        if force {
            return None;
        }
        let sso = std::fs::read_to_string(config::aws_config()).ok().and_then(|t| config::parse_aws_sso(&t, profile));
        let token = sso.as_ref().and_then(|p| sso_token(&config::sso_cache_dir(), &p.start_url));
        if let Some((at, it)) = &self.sso
            && it.st != St::Ok
            && at.elapsed() < RETRY_FAILED
            && token.is_none_or(|(_, changed)| changed.elapsed().map_or(true, |d| d > at.elapsed()))
        {
            return Some(it.clone());
        }
        let now = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64);
        if let (Some(p), Some((until, _))) = (&sso, token)
            && until > now + TOKEN_MARGIN
        {
            return Some(Item::new(St::Ok, "valid", format!("{profile} {}", p.role).trim().to_string()));
        }
        reuse(&self.sso, false, SSO_OK_REUSE)
    }

    /// The databases, concurrently. Each keeps its connection between rounds; a password comes from the
    /// Keychain once and is read again only when a login fails.
    fn check_dbs(&mut self, dbs: Vec<Db>, tunnels: &[Tunnel]) -> Vec<DbCheck> {
        let jobs: Vec<_> = dbs
            .into_iter()
            .map(|db| {
                let key = db_key(&db);
                let conn = self.conns.remove(&key);
                let pw = match (&conn, db.secret.as_ref().and_then(|s| self.passwords.get(s))) {
                    (_, Some(p)) => Some(p.clone()),
                    // with an open connection the password is only needed to reconnect: read it then
                    (Some(_), None) => None,
                    (None, None) => password(&db),
                };
                (key, db, conn, pw)
            })
            .collect();
        let tunnels = tunnels.to_vec();
        let results = self.rt.block_on(async move {
            let handles: Vec<_> = jobs
                .into_iter()
                .map(|(key, db, conn, pw)| {
                    let t = tunnels.clone();
                    tokio::spawn(async move {
                        let (r, conn, used_pw) = check_db(&db, &t, conn, pw).await;
                        (key, db, r, conn, used_pw)
                    })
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
        results
            .into_iter()
            .map(|(key, db, r, conn, used_pw)| {
                if let Some(secret) = &db.secret {
                    match (&conn, used_pw) {
                        (Some(_), Some(pw)) => {
                            self.passwords.insert(secret.clone(), pw);
                        }
                        // a failed login: maybe the password changed, read the Keychain again next time
                        (None, _) if r.st == DbSt::Fail => {
                            self.passwords.remove(secret);
                        }
                        _ => {}
                    }
                }
                if let Some(c) = conn {
                    self.conns.insert(key, c);
                }
                r
            })
            .collect()
    }
}

/// A recent ok answer (within `ok_for`), or a recent failure (within [`RETRY_FAILED`]); None = ask again.
fn reuse(last: &Option<(Instant, Item)>, force: bool, ok_for: Duration) -> Option<Item> {
    let (at, it) = last.as_ref().filter(|_| !force)?;
    let fresh = if it.st == St::Ok { ok_for } else { RETRY_FAILED };
    (at.elapsed() < fresh).then(|| it.clone())
}

/// The latest access token for `start_url` in the AWS CLI SSO cache: (expiresAt, when the file changed).
fn sso_token(dir: &Path, start_url: &str) -> Option<(i64, SystemTime)> {
    std::fs::read_dir(dir)
        .ok()?
        .flatten()
        .filter(|e| e.file_name().to_string_lossy().ends_with(".json"))
        .filter_map(|e| {
            let until = config::sso_token_expiry(&std::fs::read_to_string(e.path()).ok()?, start_url)?;
            Some((until, e.metadata().and_then(|m| m.modified()).unwrap_or(SystemTime::UNIX_EPOCH)))
        })
        .max_by_key(|(until, _)| *until)
}

fn db_key(db: &Db) -> String {
    format!("{}|{}|{}|{}|{}", db.label(), db.host, db.port, db.database, db.user)
}

fn vpn_item(v: Vpn) -> Item {
    match v {
        Vpn::Connected => Item::new(St::Ok, "connected", "FortiClient"),
        Vpn::Connecting => Item::new(St::Warn, "connecting", "FortiClient"),
        Vpn::Disconnected => Item::new(St::Fail, "off", "FortiClient"),
        Vpn::Missing => Item::new(St::Fail, "no service", "FortiClient?"),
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

/// What `wiipo-tunnel status` reports (the local port answers), without starting bash and nc: the
/// tunnels come from its config and each port gets one TCP connect to 127.0.0.1.
fn check_tunnels(cfg: &config::TunnelCfg, state_dir: &Path) -> (Item, Vec<Tunnel>) {
    let tunnels: Vec<Tunnel> = cfg
        .tunnels
        .iter()
        .map(|(name, port)| {
            let st = if port_open(*port) { TunSt::Open } else { pid_state(&state_dir.join(format!("{name}.pid"))) };
            Tunnel { name: name.clone(), port: *port, st }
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

fn port_open(port: u16) -> bool {
    let addr = std::net::SocketAddr::from(([127, 0, 0, 1], port));
    std::net::TcpStream::connect_timeout(&addr, Duration::from_secs(1)).is_ok()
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
        && !v.is_empty()
    {
        return Some(v);
    }
    let o = cmd::run("security", &["find-generic-password", "-s", "lazysql", "-a", name, "-w"], Duration::from_secs(5)).ok()?;
    let v = o.stdout.trim_end_matches('\n').to_string();
    (o.ok && !v.is_empty()).then_some(v)
}

/// One database: a `SELECT 1` on the open connection, else a new connection. Returns the result, the
/// connection to keep (None when it failed) and the password it logged in with (to cache).
async fn check_db(db: &Db, tunnels: &[Tunnel], conn: Option<Conn>, pw: Option<String>) -> (DbCheck, Option<Conn>, Option<String>) {
    let mut r = DbCheck {
        label: db.label(),
        database: db.database.clone(),
        port: db.port,
        st: DbSt::Fail,
        ms: None,
        detail: String::new(),
    };
    if let Some(t) = tunnels.iter().find(|t| t.port == db.port)
        && t.st != TunSt::Open
    {
        r.st = DbSt::NoTunnel;
        r.detail = format!("tunnel {} not open", t.name);
        return (r, None, pw);
    }
    // a broken connection (server restart, SSM session dropped) is dropped here and reconnected below
    if let Some(mut c) = conn
        && let Ok(Ok(ms)) = tokio::time::timeout(PING_TIMEOUT, c.ping()).await
    {
        r.st = DbSt::Ok;
        r.ms = Some(ms);
        return (r, Some(c), pw);
    }
    let Some(pw) = pw.or_else(|| password(db)) else {
        r.st = DbSt::NoPass;
        r.detail = db.secret.clone().unwrap_or_default();
        return (r, None, None);
    };
    let res = tokio::time::timeout(CONNECT_TIMEOUT, async {
        let mut c = match db.provider {
            Provider::SqlServer => connect_sqlserver(db, &pw).await?,
            Provider::Postgres => connect_postgres(db, &pw).await?,
        };
        let ms = c.ping().await?;
        Ok::<_, String>((c, ms))
    })
    .await;
    match res {
        Ok(Ok((c, ms))) => {
            r.st = DbSt::Ok;
            r.ms = Some(ms);
            (r, Some(c), Some(pw))
        }
        Ok(Err(e)) => {
            r.detail = first_line(&e, 60);
            (r, None, None)
        }
        Err(_) => {
            r.detail = format!("no answer in {} s", CONNECT_TIMEOUT.as_secs());
            (r, None, None)
        }
    }
}

async fn connect_sqlserver(db: &Db, pw: &str) -> Result<Conn, String> {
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
    let client = Client::connect(cfg, tcp.compat_write()).await.map_err(|e| e.to_string())?;
    Ok(Conn::Mssql(Box::new(client)))
}

async fn connect_postgres(db: &Db, pw: &str) -> Result<Conn, String> {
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
    // the connection task lives on the checker's runtime; it runs while a round runs and ends when
    // the client is dropped
    tokio::spawn(conn);
    Ok(Conn::Pg(client))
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
        let fail = Item { st: St::Fail, ..Default::default() };
        let ago = |d: Duration| Some((Instant::now() - d, ok.clone()));
        assert_eq!(reuse(&None, false, GH_OK_REUSE), None, "first round");
        assert_eq!(reuse(&ago(Duration::ZERO), false, GH_OK_REUSE), Some(ok.clone()));
        assert_eq!(reuse(&ago(Duration::ZERO), true, GH_OK_REUSE), None, "a manual check reruns them");
        assert_eq!(reuse(&ago(GH_OK_REUSE), false, GH_OK_REUSE), None, "stale");
        assert_eq!(reuse(&Some((Instant::now(), fail.clone())), false, GH_OK_REUSE), Some(fail.clone()));
        assert_eq!(reuse(&Some((Instant::now() - RETRY_FAILED, fail)), false, GH_OK_REUSE), None, "failure retried");
    }

    #[test]
    fn sso_token_from_the_cli_cache() {
        let d = tempfile::tempdir().unwrap();
        let tok = |url: &str, at: &str| format!(r#"{{"startUrl": "{url}", "accessToken": "x", "expiresAt": "{at}"}}"#);
        std::fs::write(d.path().join("a.json"), tok("https://corp/start", "2030-01-01T00:00:00Z")).unwrap();
        std::fs::write(d.path().join("b.json"), tok("https://corp/start", "2031-01-01T00:00:00Z")).unwrap();
        std::fs::write(d.path().join("c.json"), tok("https://other/start", "2032-01-01T00:00:00Z")).unwrap();
        std::fs::write(d.path().join("d.txt"), tok("https://corp/start", "2033-01-01T00:00:00Z")).unwrap();
        assert_eq!(sso_token(d.path(), "https://corp/start").map(|t| t.0), config::parse_utc("2031-01-01T00:00:00Z"));
        assert_eq!(sso_token(d.path(), "https://none/start"), None);
    }

    #[test]
    fn tunnels_by_local_port() {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let open = l.local_addr().unwrap().port();
        let closed = {
            let l2 = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
            l2.local_addr().unwrap().port()
        };
        let d = tempfile::tempdir().unwrap();
        std::fs::write(d.path().join("dead.pid"), "999999").unwrap();
        let cfg = config::TunnelCfg { profile: None, tunnels: vec![("sql".into(), open), ("dead".into(), closed), ("off".into(), closed)] };
        let (item, t) = check_tunnels(&cfg, d.path());
        assert_eq!(t.iter().map(|t| t.st).collect::<Vec<_>>(), [TunSt::Open, TunSt::Dropped, TunSt::Closed]);
        assert_eq!(item.st, St::Warn);
        assert_eq!(check_tunnels(&config::TunnelCfg::default(), d.path()).0.st, St::Fail);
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
        let (r, conn, _) = rt.block_on(check_db(db, &t, None, None));
        assert_eq!(r.st, DbSt::NoTunnel);
        assert!(conn.is_none());
    }
}
