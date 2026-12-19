//! Raw terminal mode and size, via libc (works on Linux, macOS, FreeBSD).

use std::mem::MaybeUninit;
use std::sync::Mutex;

static SAVED: Mutex<Option<libc::termios>> = Mutex::new(None);

/// Put stdin into raw mode; the original settings are kept for `restore`.
pub fn make_raw() -> Result<(), std::io::Error> {
    unsafe {
        let mut old = MaybeUninit::<libc::termios>::uninit();
        if libc::tcgetattr(0, old.as_mut_ptr()) != 0 {
            return Err(std::io::Error::last_os_error());
        }
        let old = old.assume_init();
        let mut raw = old;
        libc::cfmakeraw(&mut raw);
        raw.c_cc[libc::VMIN] = 1;
        raw.c_cc[libc::VTIME] = 0;
        if libc::tcsetattr(0, libc::TCSANOW, &raw) != 0 {
            return Err(std::io::Error::last_os_error());
        }
        *SAVED.lock().unwrap() = Some(old);
    }
    Ok(())
}

/// Restore the terminal mode saved by `make_raw` (idempotent).
pub fn restore() {
    if let Ok(mut g) = SAVED.lock() {
        if let Some(old) = g.take() {
            unsafe {
                libc::tcsetattr(0, libc::TCSANOW, &old);
            }
        }
    }
}

/// (columns, rows) of the terminal on stdout; 80x24 when unknown.
pub fn size() -> (usize, usize) {
    unsafe {
        let mut ws: libc::winsize = std::mem::zeroed();
        if libc::ioctl(1, libc::TIOCGWINSZ as _, &mut ws) != 0 || ws.ws_col == 0 {
            return (80, 24);
        }
        (ws.ws_col as usize, ws.ws_row.max(1) as usize)
    }
}
