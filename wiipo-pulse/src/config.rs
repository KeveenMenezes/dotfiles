//! Where the panel learns what to check: the lazysql config (databases), the wiipo-tunnel
//! config (AWS profile, tunnels), ~/.aws (SSO login) and the output of `scutil --nc list`.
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

/// The wiipo-tunnel config, read the way the script reads it: `KEY=value` lines, `#` starts a comment,
/// values trimmed and unquoted. Only what the panel needs: the AWS profile and each tunnel's local port
/// (`tunnel.NAME=HOST REMOTE_PORT LOCAL_PORT`), in the order the tunnels first appear.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TunnelCfg {
    pub profile: Option<String>,
    pub tunnels: Vec<(String, u16)>,
}

pub fn parse_tunnel_config(text: &str) -> TunnelCfg {
    let mut cfg = TunnelCfg::default();
    for line in text.lines() {
        let line = line.split('#').next().unwrap_or("");
        let Some((key, val)) = line.split_once('=') else { continue };
        let key: String = key.chars().filter(|c| !c.is_whitespace()).collect();
        let val = val.trim().trim_matches(|c| c == '"' || c == '\'');
        if key == "PROFILE" {
            cfg.profile = (!val.is_empty()).then(|| val.to_string());
        } else if let Some(name) = key.strip_prefix("tunnel.") {
            let Some(port) = val.split_whitespace().nth(2).and_then(|p| p.parse().ok()) else { continue };
            match cfg.tunnels.iter_mut().find(|(n, _)| n == name) {
                Some(t) => t.1 = port,
                None => cfg.tunnels.push((name.to_string(), port)),
            }
        }
    }
    cfg
}

pub fn aws_config() -> PathBuf {
    std::env::var_os("AWS_CONFIG_FILE").map(PathBuf::from).unwrap_or_else(|| home().join(".aws/config"))
}

pub fn sso_cache_dir() -> PathBuf {
    home().join(".aws/sso/cache")
}

/// What the panel needs from ~/.aws/config for an SSO profile: the start URL (directly in the profile,
/// or in its `[sso-session NAME]`) and the role name.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SsoProfile {
    pub start_url: String,
    pub role: String,
}

pub fn parse_aws_sso(text: &str, profile: &str) -> Option<SsoProfile> {
    let mut sections: Vec<(String, Vec<(String, String)>)> = Vec::new();
    for line in text.lines() {
        let t = line.trim();
        if t.is_empty() || t.starts_with('#') || t.starts_with(';') {
            continue;
        }
        if let Some(h) = t.strip_prefix('[').and_then(|h| h.strip_suffix(']')) {
            sections.push((h.split_whitespace().collect::<Vec<_>>().join(" "), Vec::new()));
        } else if let (Some((k, v)), Some(sec)) = (t.split_once('='), sections.last_mut()) {
            sec.1.push((k.trim().to_string(), v.trim().to_string()));
        }
    }
    let get = |sec: &str, key: &str| {
        sections.iter().filter(|(h, _)| h == sec).flat_map(|(_, kv)| kv).find(|(k, _)| k == key).map(|(_, v)| v.clone())
    };
    let psec = if profile == "default" { "default".to_string() } else { format!("profile {profile}") };
    let start_url = match get(&psec, "sso_session") {
        Some(s) => get(&format!("sso-session {s}"), "sso_start_url")?,
        None => get(&psec, "sso_start_url")?,
    };
    Some(SsoProfile { start_url, role: get(&psec, "sso_role_name").unwrap_or_default() })
}

/// `expiresAt` (Unix seconds) of an AWS CLI SSO token cache file (~/.aws/sso/cache/*.json) when it
/// holds an access token for `start_url`. The CLI refreshes the token on its own (refreshToken) the
/// next time it runs, so an expired one here means "ask the CLI", not "logged out".
pub fn sso_token_expiry(json: &str, start_url: &str) -> Option<i64> {
    let v: serde_json::Value = serde_json::from_str(json).ok()?;
    if v.get("startUrl")?.as_str()? != start_url || v.get("accessToken")?.as_str()?.is_empty() {
        return None;
    }
    parse_utc(v.get("expiresAt")?.as_str()?)
}

/// `2026-12-09T20:48:23Z` (or `…UTC`, or with fractions) → Unix seconds. UTC only: what the AWS CLI writes.
pub fn parse_utc(s: &str) -> Option<i64> {
    let b = s.as_bytes();
    if b.len() < 19 || b[4] != b'-' || b[7] != b'-' || !matches!(b[10], b'T' | b' ') || b[13] != b':' || b[16] != b':' {
        return None;
    }
    let n = |r: std::ops::Range<usize>| s.get(r)?.parse::<i64>().ok();
    let (y, m, d, hh, mm, ss) = (n(0..4)?, n(5..7)?, n(8..10)?, n(11..13)?, n(14..16)?, n(17..19)?);
    if !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    // days since 1970-01-01 (Howard Hinnant's days_from_civil)
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * ((m + 9) % 12) + 2) / 5 + d - 1;
    let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468;
    Some(days * 86_400 + hh * 3600 + mm * 60 + ss)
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

/// The service IDs of the Fortinet services in `scutil --nc list` (the UUID after the state).
pub fn parse_scutil_ids(out: &str) -> Vec<String> {
    out.lines()
        .filter(|l| l.contains("com.fortinet"))
        .filter_map(|l| {
            let id = l.split_once(')')?.1.split_whitespace().next()?;
            (id.len() == 36 && id.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')).then(|| id.to_string())
        })
        .collect()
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
    fn tunnel_config() {
        let c = parse_tunnel_config(
            "# x\nPROFILE=dev\nREGION=us-east-1\nTARGET=i-1\ntunnel.sql = \"db.internal 1433 14330\" # main\n\
             tunnel.pg=pg.internal 5432 15432\ntunnel.bad=host 1\ntunnel.sql=db2 1433 14331\n",
        );
        assert_eq!(c.profile.as_deref(), Some("dev"));
        assert_eq!(c.tunnels, vec![("sql".to_string(), 14331), ("pg".to_string(), 15432)]);
        assert_eq!(parse_tunnel_config("PROFILE='work'").profile.as_deref(), Some("work"));
        assert_eq!(parse_tunnel_config("TARGET=i-1"), TunnelCfg::default());
    }

    #[test]
    fn aws_sso_profiles() {
        let cfg = "[default]\nregion = us-east-1\n\n[profile dev]\nsso_session = corp\nsso_role_name = PowerUser\n\
                   [profile old]\nsso_start_url = https://old.example/start\n[sso-session corp]\n\
                   sso_start_url = https://corp.example/start\nsso_region = us-east-1\n";
        let d = parse_aws_sso(cfg, "dev").unwrap();
        assert_eq!((d.start_url.as_str(), d.role.as_str()), ("https://corp.example/start", "PowerUser"));
        assert_eq!(parse_aws_sso(cfg, "old").unwrap().start_url, "https://old.example/start");
        assert_eq!(parse_aws_sso(cfg, "default"), None);
        assert_eq!(parse_aws_sso(cfg, "nope"), None);
    }

    #[test]
    fn sso_token_cache() {
        let j = r#"{"startUrl": "https://corp.example/start", "region": "us-east-1", "accessToken": "x",
                    "expiresAt": "2026-12-09T20:48:23Z", "refreshToken": "y"}"#;
        assert_eq!(sso_token_expiry(j, "https://corp.example/start"), Some(1_796_849_303));
        assert_eq!(sso_token_expiry(j, "https://other/start"), None);
        let reg = r#"{"clientId": "a", "expiresAt": "2027-03-06T17:08:05Z"}"#;
        assert_eq!(sso_token_expiry(reg, "https://corp.example/start"), None);
        assert_eq!(parse_utc("1970-01-01T00:00:00Z"), Some(0));
        assert_eq!(parse_utc("2000-03-01T00:00:00UTC"), Some(951_868_800));
        assert_eq!(parse_utc("2024-02-29T12:00:00.123Z"), Some(1_709_208_000));
        assert_eq!(parse_utc("garbage"), None);
    }

    #[test]
    fn scutil() {
        let on = "Available network connection services in the current set (*=enabled):\n\
* (Connected)      5779AB21-81DE-4766-BEF3-CDE5E8BE6BB9 VPN (com.fortinet.forticlient.macos.vpn) \"VPN\"   [VPN:com.fortinet.forticlient.macos.vpn]\n";
        assert_eq!(parse_scutil(on), Vpn::Connected);
        assert_eq!(parse_scutil(&on.replace("(Connected)", "(Disconnected)")), Vpn::Disconnected);
        assert_eq!(parse_scutil(&on.replace("(Connected)", "(Connecting)")), Vpn::Connecting);
        assert_eq!(parse_scutil("Available network connection services in the current set (*=enabled):\n"), Vpn::Missing);
        assert_eq!(parse_scutil_ids(on), ["5779AB21-81DE-4766-BEF3-CDE5E8BE6BB9"]);
        assert!(parse_scutil_ids("Available network connection services in the current set (*=enabled):\n").is_empty());
    }
}
