//! The state file herdr's bar reads (herdr/scripts/pulse-status.sh): one per running panel, at
//! `$TMPDIR/wiipo-pulse.XXXXXX/state`, `key='value'` lines. The bar picks the most recent one and
//! calls the panel stopped when `last_check` is more than 60 s old.

use std::ffi::{CStr, CString};
use std::io::Write;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

pub struct StateDir {
    dir: PathBuf,
}

/// $TMPDIR, else the macOS per-user temp folder (what `getconf DARWIN_USER_TEMP_DIR` gives the bar).
pub fn tmp_root() -> PathBuf {
    if let Some(t) = std::env::var_os("TMPDIR").filter(|t| !t.is_empty()) {
        return PathBuf::from(t);
    }
    #[cfg(target_os = "macos")]
    {
        let mut buf = vec![0u8; 1024];
        // SAFETY: confstr writes at most buf.len() bytes, NUL-terminated
        let n = unsafe { libc::confstr(libc::_CS_DARWIN_USER_TEMP_DIR, buf.as_mut_ptr().cast(), buf.len()) };
        if n > 0 && n <= buf.len()
            && let Ok(s) = CStr::from_bytes_until_nul(&buf) {
                return PathBuf::from(s.to_string_lossy().into_owned());
            }
    }
    PathBuf::from("/tmp")
}

impl StateDir {
    /// Creates a fresh `wiipo-pulse.XXXXXX` (mode 0700) under `root`, after removing the ones left
    /// behind by panels that died without cleaning up (their `pid` is gone).
    pub fn create(root: &Path) -> std::io::Result<Self> {
        remove_stale(root);
        let tpl = CString::new(root.join("wiipo-pulse.XXXXXX").as_os_str().as_bytes())?;
        let mut raw = tpl.into_bytes_with_nul();
        // SAFETY: raw is a writable NUL-terminated template; mkdtemp replaces the X's in place
        let p = unsafe { libc::mkdtemp(raw.as_mut_ptr().cast()) };
        if p.is_null() {
            return Err(std::io::Error::last_os_error());
        }
        raw.pop();
        let dir = PathBuf::from(std::ffi::OsStr::from_bytes(&raw));
        std::fs::write(dir.join("pid"), std::process::id().to_string())?;
        Ok(StateDir { dir })
    }

    pub fn path(&self) -> PathBuf {
        self.dir.join("state")
    }

    /// Atomic: written to a temp file, then renamed over `state`, so the bar never reads half a file.
    /// No fsync: the rename is enough for readers, and a state file need not survive a crash.
    pub fn write(&self, kv: &[(&str, String)]) -> std::io::Result<()> {
        let tmp = self.dir.join("state.tmp");
        std::fs::File::create(&tmp)?.write_all(render(kv).as_bytes())?;
        std::fs::rename(tmp, self.path())
    }

    pub fn remove(&self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

impl Drop for StateDir {
    fn drop(&mut self) {
        self.remove();
    }
}

/// `key='value'` lines; a value never carries a quote or a newline (the bar strips quotes and reads
/// one line per key).
pub fn render(kv: &[(&str, String)]) -> String {
    kv.iter()
        .map(|(k, v)| {
            let v: String = v.chars().filter(|c| *c != '\'' && *c != '\n' && *c != '\r').collect();
            format!("{k}='{v}'\n")
        })
        .collect()
}

fn remove_stale(root: &Path) {
    let Ok(entries) = std::fs::read_dir(root) else { return };
    for e in entries.flatten() {
        let name = e.file_name();
        if !name.to_string_lossy().starts_with("wiipo-pulse.") {
            continue;
        }
        let pid = std::fs::read_to_string(e.path().join("pid")).ok().and_then(|p| p.trim().parse::<i32>().ok());
        let dead = match pid {
            Some(p) => !crate::checks::alive(p),
            // no pid file: an old panel or a half-created dir; only drop it once it is clearly stale
            None => e.metadata().and_then(|m| m.modified()).is_ok_and(|t| t.elapsed().is_ok_and(|d| d.as_secs() > 120)),
        };
        if dead {
            let _ = std::fs::remove_dir_all(e.path());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn renders_quoted_lines() {
        let s = render(&[("a", "ok".into()), ("b", "it's\nbad".into()), ("c", String::new())]);
        assert_eq!(s, "a='ok'\nb='itsbad'\nc=''\n");
    }

    #[test]
    fn creates_writes_and_cleans() {
        let root = tempfile::tempdir().unwrap();
        // a dir left by a dead panel goes away; a live one stays
        let dead = root.path().join("wiipo-pulse.dead00");
        std::fs::create_dir(&dead).unwrap();
        std::fs::write(dead.join("pid"), "999999").unwrap();
        let live = root.path().join("wiipo-pulse.live00");
        std::fs::create_dir(&live).unwrap();
        std::fs::write(live.join("pid"), std::process::id().to_string()).unwrap();

        let sd = StateDir::create(root.path()).unwrap();
        assert!(!dead.exists());
        assert!(live.exists());
        let name = sd.dir.file_name().unwrap().to_string_lossy().into_owned();
        assert!(name.starts_with("wiipo-pulse.") && name.len() == "wiipo-pulse.XXXXXX".len());
        sd.write(&[("vpn_state", "ok".into())]).unwrap();
        assert_eq!(std::fs::read_to_string(sd.path()).unwrap(), "vpn_state='ok'\n");
        let dir = sd.dir.clone();
        drop(sd);
        assert!(!dir.exists());
    }
}
