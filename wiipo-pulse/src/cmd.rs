//! Runs external commands (scutil, aws, gh, wiipo-tunnel, security) with a timeout.

use std::io::Read;
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;
use std::thread;
use std::time::Duration;

pub struct Out {
    pub ok: bool,
    pub stdout: String,
    pub stderr: String,
}

/// Runs `prog args…` with stdin closed and waits at most `timeout`. Err is a short reason
/// ("not found", "timed out") ready to show.
pub fn run(prog: &str, args: &[&str], timeout: Duration) -> Result<Out, String> {
    let mut child = Command::new(prog)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| match e.kind() {
            std::io::ErrorKind::NotFound => format!("{prog} not found"),
            _ => format!("{prog}: {e}"),
        })?;
    // the pipes are drained in threads so a chatty command never blocks on a full buffer; a third
    // thread blocks in wait(): this one sleeps until the child exits or the timeout, no polling
    let out = reader(child.stdout.take());
    let err = reader(child.stderr.take());
    let pid = child.id() as libc::pid_t;
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        let _ = tx.send(child.wait());
    });
    match rx.recv_timeout(timeout) {
        Ok(Ok(status)) => Ok(Out {
            ok: status.success(),
            stdout: out.join().unwrap_or_default(),
            stderr: err.join().unwrap_or_default(),
        }),
        Ok(Err(e)) => Err(format!("{prog}: {e}")),
        Err(_) => {
            // not reaped yet (the waiter still blocks in wait()), so the pid is still this child's;
            // the waiter reaps it. The reader threads are left behind: a grandchild may hold the pipes.
            // SAFETY: plain kill(2) on our own child
            unsafe { libc::kill(pid, libc::SIGKILL) };
            Err(format!("{prog} timed out"))
        }
    }
}

fn reader<R: Read + Send + 'static>(pipe: Option<R>) -> thread::JoinHandle<String> {
    thread::spawn(move || {
        let mut s = String::new();
        if let Some(mut p) = pipe {
            let _ = p.read_to_string(&mut s);
        }
        s
    })
}

/// Starts `prog args…` in its own session, detached from the panel's terminal: it survives the
/// panel quitting (the dtach pty closing sends SIGHUP to the panel's session, not to this one).
/// Output goes nowhere. Returns the child so the caller may wait for it (from a thread).
pub fn spawn_detached(prog: &str, args: &[&str]) -> std::io::Result<Child> {
    let mut c = Command::new(prog);
    c.args(args).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    // SAFETY: setsid is async-signal-safe and touches no memory of the parent
    unsafe {
        c.pre_exec(|| {
            libc::setsid();
            Ok(())
        });
    }
    c.spawn()
}

/// First non-empty line, trimmed and cut to `max` characters: error text for a narrow panel.
pub fn first_line(s: &str, max: usize) -> String {
    let line = s.lines().map(str::trim).find(|l| !l.is_empty()).unwrap_or("");
    cut(line, max)
}

pub fn cut(s: &str, max: usize) -> String {
    if s.chars().count() <= max {
        s.to_string()
    } else {
        let mut t: String = s.chars().take(max.saturating_sub(1)).collect();
        t.push('…');
        t
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn runs_and_captures() {
        let o = run("sh", &["-c", "echo hi; echo err >&2; exit 3"], Duration::from_secs(5)).unwrap();
        assert!(!o.ok);
        assert_eq!(o.stdout.trim(), "hi");
        assert_eq!(o.stderr.trim(), "err");
    }

    #[test]
    fn times_out() {
        let e = run("sleep", &["5"], Duration::from_millis(200)).err().unwrap();
        assert_eq!(e, "sleep timed out");
    }

    #[test]
    fn not_found() {
        let e = run("no-such-command-xyz", &[], Duration::from_secs(1)).err().unwrap();
        assert!(e.contains("not found"));
    }

    #[test]
    fn cuts() {
        assert_eq!(cut("abcdef", 4), "abc…");
        assert_eq!(cut("abc", 4), "abc");
        assert_eq!(first_line("\n  Login failed for user.\nmore", 40), "Login failed for user.");
    }
}
