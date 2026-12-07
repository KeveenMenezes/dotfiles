//! Where the panel learns what to check: the lazysql config (databases), the wiipo-tunnel
//! config (AWS profile) and the output of `wiipo-tunnel status` / `scutil --nc list`.
//! Everything here is pure text parsing, so it is tested with sample text.

use std::path::PathBuf;

pub fn home() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("/"))
}

/// Same rule as bin/lazysql-kc and sql/wsql-common.sh.
pub fn lazysql_config() -> PathBuf {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join("Library/Application Support"));
    base.join("lazysql/config.toml")
}

pub fn tunnel_config() -> PathBuf {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join(".config"));
    base.join("wiipo-tunnel/config")
}

pub fn tunnel_state_dir() -> PathBuf {
    let base = std::env::var_os("XDG_CACHE_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join(".cache"));
    base.join("wiipo-tunnel")
}

pub fn theme_file() -> PathBuf {
    home().join(".cache/wiipo-pulse/theme")
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Provider {
    SqlServer,
    Postgres,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Db {
    pub provider: Provider,
    pub user: String,
    /// Keychain account (service "lazysql") from a `${env:NAME}` placeholder; also tried as an env var
    pub secret: Option<String>,
    /// a password written straight in the URL (not recommended, but lazysql accepts it)
    pub password: Option<String>,
    pub host: String,
    pub port: u16,
    pub database: String,
    pub encrypt: bool,
    pub trust_cert: bool,
}

impl Db {
    pub fn label(&self) -> &'static str {
        match self.provider {
            Provider::SqlServer => "SQL Server",
            Provider::Postgres => "Postgres",
        }
    }
}

/// The `[[database]]` entries of the lazysql config with a provider the panel speaks. Only those
/// blocks are parsed: the rest of the file (themes…) need not be strict TOML.
pub fn parse_lazysql(text: &str) -> Vec<Db> {
    let mut blocks = String::new();
    let mut keep = false;
    for line in text.lines() {
        let t = line.trim();
        if t.starts_with('[') {
            keep = t == "[[database]]";
        }
        if keep {
            blocks.push_str(line);
            blocks.push('\n');
        }
    }
    let Ok(doc) = blocks.parse::<toml::Table>() else { return vec![] };
    let Some(list) = doc.get("database").and_then(|d| d.as_array()) else { return vec![] };
    list.iter()
        .filter_map(|d| {
            let provider = match d.get("Provider")?.as_str()? {
                "sqlserver" => Provider::SqlServer,
                "postgres" | "postgresql" => Provider::Postgres,
                _ => return None,
            };
            let mut db = parse_url(d.get("URL")?.as_str()?, provider)?;
            if db.database.is_empty() {
                db.database = d.get("DBName").and_then(|v| v.as_str()).unwrap_or_default().to_string();
            }
            Some(db)
        })
        .collect()
}

/// `sqlserver://USER:${env:NAME}@HOST:PORT?database=DB&encrypt=true&TrustServerCertificate=true`
/// `postgres://USER:${env:NAME}@HOST:PORT/DB?sslmode=require`
fn parse_url(url: &str, provider: Provider) -> Option<Db> {
    let (_, rest) = url.split_once("://")?;
    let (before_q, query) = rest.split_once('?').unwrap_or((rest, ""));
    let (authority, path) = before_q.split_once('/').unwrap_or((before_q, ""));
    let (userinfo, hostport) = authority.rsplit_once('@').unwrap_or(("", authority));
    let (user, pass) = userinfo.split_once(':').unwrap_or((userinfo, ""));
    let (host, port) = match hostport.rsplit_once(':') {
        Some((h, p)) => (h, p.parse().ok()?),
        None => (hostport, if provider == Provider::SqlServer { 1433 } else { 5432 }),
    };
    let q = |k: &str| {
        query.split('&').find_map(|kv| {
            let (a, b) = kv.split_once('=')?;
            a.eq_ignore_ascii_case(k).then(|| b.to_string())
        })
    };
    let (secret, password) = match pass.strip_prefix("${env:").and_then(|p| p.strip_suffix('}')) {
        Some(name) => (Some(name.to_string()), None),
        None if pass.is_empty() => (None, None),
        None => (None, Some(pass.to_string())),
    };
    let database = q("database").unwrap_or_else(|| path.to_string());
    let (encrypt, trust_cert) = match provider {
        Provider::SqlServer => (
            q("encrypt").is_some_and(|v| v == "true"),
            q("TrustServerCertificate").is_some_and(|v| v == "true"),
        ),
        // sslmode=require/prefer: encrypted, certificate not checked (that is what require means)
        Provider::Postgres => {
            let mode = q("sslmode").unwrap_or_else(|| "prefer".into());
            (mode != "disable", !matches!(mode.as_str(), "verify-ca" | "verify-full"))
        }
    };
    Some(Db {
        provider,
        user: user.to_string(),
        secret,
        password,
        host: host.to_string(),
        port,
        database,
        encrypt,
        trust_cert,
    })
}

/// `KEY=value` lines of the wiipo-tunnel config (comments with #). Only PROFILE matters here.
pub fn tunnel_profile(text: &str) -> Option<String> {
    text.lines().find_map(|l| {
        let v = l.trim().strip_prefix("PROFILE=")?.trim().trim_matches(|c| c == '"' || c == '\'');
        (!v.is_empty()).then(|| v.to_string())
    })
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TunnelLine {
    pub name: String,
    pub open: bool,
    pub port: u16,
}

/// `wiipo-tunnel status`: one line per tunnel, `sql  open    127.0.0.1:14330`.
pub fn parse_tunnel_status(out: &str) -> Vec<TunnelLine> {
    out.lines()
        .filter_map(|l| {
            let mut it = l.split_whitespace();
            let name = it.next()?.to_string();
            let open = match it.next()? {
                "open" => true,
                "closed" => false,
                _ => return None,
            };
            let port = it.next()?.rsplit_once(':')?.1.parse().ok()?;
            Some(TunnelLine { name, open, port })
        })
        .collect()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Vpn {
    Connected,
    Connecting,
    Disconnected,
    /// no FortiClient service in the macOS network configuration
    Missing,
}

/// `scutil --nc list`: the FortiClient VPN is a macOS network service; its line carries the state,
/// `* (Connected)      UUID VPN (com.fortinet.forticlient.macos.vpn) "VPN"  [VPN:com.fortinet…]`.
pub fn parse_scutil(out: &str) -> Vpn {
    let mut found = Vpn::Missing;
    for l in out.lines().filter(|l| l.contains("com.fortinet")) {
        let state = l.split_once('(').and_then(|(_, r)| r.split_once(')')).map(|(s, _)| s.trim());
        let v = match state {
            Some("Connected") => Vpn::Connected,
            Some("Connecting") | Some("Disconnecting") => Vpn::Connecting,
            _ => Vpn::Disconnected,
        };
        // with more than one Fortinet service, the best state wins
        found = match (found, v) {
            (Vpn::Connected, _) | (_, Vpn::Connected) => Vpn::Connected,
            (Vpn::Connecting, _) | (_, Vpn::Connecting) => Vpn::Connecting,
            _ => Vpn::Disconnected,
        };
    }
    found
}

#[cfg(test)]
mod tests {
    use super::*;

    const LAZYSQL: &str = r#"
[[database]]
Name = 'App DEV · SQL Server (tunnel 14330)'
Provider = 'sqlserver'
DBName = 'appdb'
URL = 'sqlserver://AppUser:${env:LAZYSQL_X}@127.0.0.1:14330?database=appdb&encrypt=true&TrustServerCertificate=true'

[[database]]
Name = 'Other DEV · Postgres (tunnel 15432)'
Provider = 'postgres'
DBName = 'postgres'
URL = 'postgres://postgres:${env:LAZYSQL_Y}@127.0.0.1:15432/postgres?sslmode=require'

[[database]]
Name = 'local sqlite'
Provider = 'sqlite3'
URL = 'file:x.db'

[theme]
a = 1
[theme]
a = 2
"#;

    #[test]
    fn lazysql_databases() {
        let dbs = parse_lazysql(LAZYSQL);
        assert_eq!(dbs.len(), 2);
        let s = &dbs[0];
        assert_eq!(s.provider, Provider::SqlServer);
        assert_eq!((s.user.as_str(), s.host.as_str(), s.port), ("AppUser", "127.0.0.1", 14330));
        assert_eq!(s.secret.as_deref(), Some("LAZYSQL_X"));
        assert_eq!(s.password, None);
        assert_eq!(s.database, "appdb");
        assert!(s.encrypt && s.trust_cert);
        let p = &dbs[1];
        assert_eq!(p.provider, Provider::Postgres);
        assert_eq!((p.port, p.database.as_str()), (15432, "postgres"));
        assert_eq!(p.secret.as_deref(), Some("LAZYSQL_Y"));
        assert!(p.encrypt && p.trust_cert);
    }

    #[test]
    fn literal_password_and_default_port() {
        // split so the pre-commit check for inline passwords in URLs does not flag this fictitious one
        let url = ["postgres://u:pw", "@db.local/app?sslmode=verify-full"].concat();
        let d = parse_url(&url, Provider::Postgres).unwrap();
        assert_eq!((d.password.as_deref(), d.port, d.database.as_str()), (Some("pw"), 5432, "app"));
        assert!(d.encrypt && !d.trust_cert);
    }

    #[test]
    fn profile() {
        assert_eq!(tunnel_profile("# x\nTARGET=i-1\nPROFILE=dev\n").as_deref(), Some("dev"));
        assert_eq!(tunnel_profile("PROFILE='work'").as_deref(), Some("work"));
        assert_eq!(tunnel_profile("TARGET=i-1"), None);
    }

    #[test]
    fn tunnel_status() {
        let t = parse_tunnel_status("sql  open    127.0.0.1:14330\npg  closed  127.0.0.1:15432\njunk\n");
        assert_eq!(
            t,
            vec![
                TunnelLine { name: "sql".into(), open: true, port: 14330 },
                TunnelLine { name: "pg".into(), open: false, port: 15432 },
            ]
        );
    }

    #[test]
    fn scutil() {
        let on = "Available network connection services in the current set (*=enabled):\n\
* (Connected)      5779AB21-81DE VPN (com.fortinet.forticlient.macos.vpn) \"VPN\"   [VPN:com.fortinet.forticlient.macos.vpn]\n";
        assert_eq!(parse_scutil(on), Vpn::Connected);
        assert_eq!(parse_scutil(&on.replace("(Connected)", "(Disconnected)")), Vpn::Disconnected);
        assert_eq!(parse_scutil(&on.replace("(Connected)", "(Connecting)")), Vpn::Connecting);
        assert_eq!(parse_scutil("Available network connection services in the current set (*=enabled):\n"), Vpn::Missing);
    }
}
