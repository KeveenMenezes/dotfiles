//! The state of a VPN service straight from macOS's SystemConfiguration, which is what
//! `scutil --nc list` asks too: ~0.2 ms in-process instead of ~7 ms of CPU to start scutil. The
//! service IDs still come from `scutil --nc list` (see checks.rs), only once in a while.

use std::ffi::c_void;

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFStringCreateWithBytes(alloc: *const c_void, bytes: *const u8, len: isize, encoding: u32, external: u8) -> *const c_void;
    fn CFRelease(cf: *const c_void);
}

#[link(name = "SystemConfiguration", kind = "framework")]
unsafe extern "C" {
    fn SCNetworkConnectionCreateWithServiceID(alloc: *const c_void, service_id: *const c_void, callout: *const c_void, ctx: *const c_void) -> *const c_void;
    fn SCNetworkConnectionGetStatus(conn: *const c_void) -> i32;
}

const UTF8: u32 = 0x0800_0100;

/// SCNetworkConnectionStatus
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Status {
    /// no such service (it was removed, or the ID is stale): look the IDs up again
    Invalid,
    Disconnected,
    Connecting,
    Connected,
    Disconnecting,
}

pub fn status(service_id: &str) -> Status {
    // SAFETY: CoreFoundation create/release pairs on objects we own; null checked before use
    let raw = unsafe {
        let id = CFStringCreateWithBytes(std::ptr::null(), service_id.as_ptr(), service_id.len() as isize, UTF8, 0);
        if id.is_null() {
            return Status::Invalid;
        }
        let conn = SCNetworkConnectionCreateWithServiceID(std::ptr::null(), id, std::ptr::null(), std::ptr::null());
        let st = if conn.is_null() { -1 } else { SCNetworkConnectionGetStatus(conn) };
        if !conn.is_null() {
            CFRelease(conn);
        }
        CFRelease(id);
        st
    };
    match raw {
        0 => Status::Disconnected,
        1 => Status::Connecting,
        2 => Status::Connected,
        3 => Status::Disconnecting,
        _ => Status::Invalid,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unknown_service_is_invalid() {
        assert_eq!(status("00000000-0000-0000-0000-000000000000"), Status::Invalid);
    }
}
