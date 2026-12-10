//! The panel's only wait: one kqueue (macOS) that wakes the main thread for
//!   - keys on the terminal, and the terminal going away (EOF/EIO on read: quit)
//!   - a result from the checker thread (EVFILT_USER, triggered through a [`Waker`])
//!   - SIGWINCH (dtach reattaching, a resize), SIGTERM/SIGHUP/SIGINT (quit)
//!   - the parent exiting (dtach killed: quit, never left behind as an orphan)
//!   - the theme file changing (`bin/theme` writes ~/.cache/wiipo-pulse/theme)
//!
//! Between those the process sleeps in kevent(2) with no timeout: no polling, no timer. (The panel
//! used to poll the terminal through crossterm every 250 ms–1 s; when its terminal was closed the read
//! returned EOF at once, forever, and it spun at 100 % of a core without ever seeing the stop flag.)

use std::ffi::CString;
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

pub enum Ev {
    /// bytes typed on the terminal (see [`keys`])
    Input(Vec<u8>),
    /// the checker or a command sent something: drain the channel
    Wake,
    Resize,
    Theme,
    Quit,
}

const USER_ID: usize = 1;
const TTY: RawFd = 0;

pub struct Events {
    kq: OwnedFd,
    theme_file: PathBuf,
    theme_fds: Vec<OwnedFd>,
}

/// Wakes the main thread from another thread. Copy + Send: just the kqueue's fd.
#[derive(Clone, Copy)]
pub struct Waker(RawFd);

impl Waker {
    pub fn wake(&self) {
        let ev = kev(USER_ID, libc::EVFILT_USER, 0, libc::NOTE_TRIGGER);
        // SAFETY: one change, no events out; an error (kqueue already closed at exit) is harmless
        unsafe { libc::kevent(self.0, &ev, 1, std::ptr::null_mut(), 0, std::ptr::null()) };
    }
}

fn kev(ident: usize, filter: i16, flags: u16, fflags: u32) -> libc::kevent {
    libc::kevent { ident, filter, flags, fflags, data: 0, udata: std::ptr::null_mut() }
}

extern "C" fn noop(_: libc::c_int) {}

impl Events {
    pub fn new(theme_file: &Path) -> io::Result<Self> {
        // SAFETY: kqueue() returns a new fd or -1
        let kq = unsafe { libc::kqueue() };
        if kq < 0 {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: kq is a fresh fd we own
        let kq = unsafe { OwnedFd::from_raw_fd(kq) };
        let mut e = Events { kq, theme_file: theme_file.to_path_buf(), theme_fds: Vec::new() };
        // SAFETY: isatty only inspects the fd (not a terminal only in tests: run() requires one)
        if unsafe { libc::isatty(TTY) } == 1 {
            e.add(kev(TTY as usize, libc::EVFILT_READ, libc::EV_ADD, 0))?;
        }
        e.add(kev(USER_ID, libc::EVFILT_USER, libc::EV_ADD | libc::EV_CLEAR, 0))?;
        for sig in [libc::SIGWINCH, libc::SIGTERM, libc::SIGHUP, libc::SIGINT] {
            // A no-op handler, not SIG_IGN: kqueue sees the signal either way, but an ignored signal
            // would stay ignored in every command the panel starts (wiipo-tunnel could not be stopped).
            // SA_RESTART: other threads' reads and waits are not interrupted.
            // SAFETY: the handler does nothing
            unsafe {
                let mut sa: libc::sigaction = std::mem::zeroed();
                sa.sa_sigaction = noop as *const () as libc::sighandler_t;
                sa.sa_flags = libc::SA_RESTART;
                libc::sigaction(sig, &sa, std::ptr::null_mut());
            }
            e.add(kev(sig as usize, libc::EVFILT_SIGNAL, libc::EV_ADD, 0))?;
        }
        // the parent (dtach's master, or the shell) exiting means nobody can see or stop the panel
        // SAFETY: getppid never fails
        let ppid = unsafe { libc::getppid() };
        if ppid <= 1 {
            return Err(io::Error::other("no parent process (orphaned): not starting"));
        }
        e.add(kev(ppid as usize, libc::EVFILT_PROC, libc::EV_ADD | libc::EV_ONESHOT, libc::NOTE_EXIT))
            .map_err(|err| io::Error::other(format!("watching the parent process: {err}")))?;
        e.watch_theme();
        Ok(e)
    }

    pub fn waker(&self) -> Waker {
        Waker(self.kq.as_raw_fd())
    }

    fn add(&self, ev: libc::kevent) -> io::Result<()> {
        // SAFETY: one change, no events out
        let n = unsafe { libc::kevent(self.kq.as_raw_fd(), &ev, 1, std::ptr::null_mut(), 0, std::ptr::null()) };
        if n < 0 { Err(io::Error::last_os_error()) } else { Ok(()) }
    }

    /// (Re)arms the watch on the theme file and its folder: the folder catches the file being created
    /// or replaced, the file catches it being rewritten in place (what `bin/theme` does). Closing the
    /// old fds drops their watches.
    fn watch_theme(&mut self) {
        self.theme_fds.clear();
        let dir = self.theme_file.parent().map(Path::to_path_buf).unwrap_or_default();
        let _ = std::fs::create_dir_all(&dir);
        let flags = libc::NOTE_WRITE | libc::NOTE_EXTEND | libc::NOTE_ATTRIB | libc::NOTE_DELETE | libc::NOTE_RENAME;
        for p in [dir, self.theme_file.clone()] {
            let Ok(c) = CString::new(p.as_os_str().as_bytes()) else { continue };
            // SAFETY: a NUL-terminated path; O_EVTONLY opens for notifications only
            let fd = unsafe { libc::open(c.as_ptr(), libc::O_EVTONLY | libc::O_CLOEXEC) };
            if fd < 0 {
                continue;
            }
            // SAFETY: fd was just opened by us
            let fd = unsafe { OwnedFd::from_raw_fd(fd) };
            if self.add(kev(fd.as_raw_fd() as usize, libc::EVFILT_VNODE, libc::EV_ADD | libc::EV_CLEAR, flags)).is_ok() {
                self.theme_fds.push(fd);
            }
        }
    }

    /// Sleeps until something happens, or `timeout` (None: no timeout).
    pub fn wait(&mut self, timeout: Option<Duration>) -> io::Result<Vec<Ev>> {
        let mut evs: [libc::kevent; 16] = unsafe { std::mem::zeroed() };
        let ts = timeout.map(|d| libc::timespec { tv_sec: d.as_secs() as libc::time_t, tv_nsec: d.subsec_nanos() as libc::c_long });
        let tsp = ts.as_ref().map_or(std::ptr::null(), |t| t as *const libc::timespec);
        // SAFETY: evs has room for 16 events
        let n = unsafe { libc::kevent(self.kq.as_raw_fd(), std::ptr::null(), 0, evs.as_mut_ptr(), evs.len() as i32, tsp) };
        if n < 0 {
            let err = io::Error::last_os_error();
            return if err.kind() == io::ErrorKind::Interrupted { Ok(vec![]) } else { Err(err) };
        }
        let mut out = Vec::new();
        let mut theme = false;
        for ev in &evs[..n as usize] {
            match ev.filter {
                libc::EVFILT_READ => out.push(read_tty()),
                libc::EVFILT_USER => out.push(Ev::Wake),
                libc::EVFILT_SIGNAL if ev.ident == libc::SIGWINCH as usize => out.push(Ev::Resize),
                libc::EVFILT_SIGNAL | libc::EVFILT_PROC => out.push(Ev::Quit),
                libc::EVFILT_VNODE => theme = true,
                _ => {}
            }
        }
        if theme {
            self.watch_theme();
            out.push(Ev::Theme);
        }
        Ok(out)
    }
}

/// What is waiting on the terminal. EOF or an error (the terminal is gone) means quit.
fn read_tty() -> Ev {
    let mut buf = [0u8; 256];
    // SAFETY: reads into our buffer; kqueue said there is something (data or EOF), so it does not block
    let n = unsafe { libc::read(TTY, buf.as_mut_ptr().cast(), buf.len()) };
    if n > 0 {
        return Ev::Input(buf[..n as usize].to_vec());
    }
    if n < 0 && matches!(io::Error::last_os_error().raw_os_error(), Some(libc::EAGAIN | libc::EINTR)) {
        return Ev::Input(Vec::new());
    }
    Ev::Quit
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Key {
    Quit,
    /// `q`: dtach takes it in the popup; outside it only explains
    Hide,
    Check,
    Tunnels,
    Login,
    Redraw,
}

/// Raw-mode bytes → the panel's keys. Escape sequences (arrows, function keys, focus reports) are
/// skipped whole, so their letters never count as keys.
pub fn keys(b: &[u8]) -> Vec<Key> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < b.len() {
        match b[i] {
            0x1b => {
                i += 1;
                match b.get(i) {
                    // CSI: parameters up to a final byte 0x40..=0x7e
                    Some(b'[') => {
                        i += 1;
                        while i < b.len() && !(0x40..=0x7e).contains(&b[i]) {
                            i += 1;
                        }
                    }
                    // SS3 (F1–F4, application arrows): one more byte
                    Some(b'O') => i += 1,
                    _ => {}
                }
            }
            b'Q' | 0x03 => out.push(Key::Quit),
            b'q' => out.push(Key::Hide),
            b'r' => out.push(Key::Check),
            b't' => out.push(Key::Tunnels),
            b'l' => out.push(Key::Login),
            0x0c => out.push(Key::Redraw),
            _ => {}
        }
        i += 1;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_keys_and_skips_escape_sequences() {
        assert_eq!(keys(b"r"), [Key::Check]);
        assert_eq!(keys(b"Q"), [Key::Quit]);
        assert_eq!(keys(&[0x03]), [Key::Quit]);
        assert_eq!(keys(&[0x0c]), [Key::Redraw]);
        assert_eq!(keys(b"tlq"), [Key::Tunnels, Key::Login, Key::Hide]);
        // up arrow, F1, a cursor report with letters, focus in: none of them are keys
        assert_eq!(keys(b"\x1b[A\x1bOP\x1b[12;40R\x1b[I"), []);
        assert_eq!(keys(b"\x1b[1;5Dr"), [Key::Check]);
        assert_eq!(keys(b"\x1b"), []);
    }

    #[test]
    fn waker_and_theme_wake_the_loop() {
        let d = tempfile::tempdir().unwrap();
        let theme = d.path().join("pulse/theme");
        let mut e = Events::new(&theme).unwrap();
        assert!(e.wait(Some(Duration::from_millis(10))).unwrap().iter().all(|ev| !matches!(ev, Ev::Wake | Ev::Theme)));
        let w = e.waker();
        std::thread::spawn(move || w.wake()).join().unwrap();
        assert!(e.wait(Some(Duration::from_secs(2))).unwrap().iter().any(|ev| matches!(ev, Ev::Wake)));
        // created (folder watch), then rewritten in place (file watch)
        std::fs::write(&theme, "kanagawa").unwrap();
        assert!(e.wait(Some(Duration::from_secs(2))).unwrap().iter().any(|ev| matches!(ev, Ev::Theme)));
        std::fs::write(&theme, "gruvbox").unwrap();
        assert!(e.wait(Some(Duration::from_secs(2))).unwrap().iter().any(|ev| matches!(ev, Ev::Theme)));
    }
}
