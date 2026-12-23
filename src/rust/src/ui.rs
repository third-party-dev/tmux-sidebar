//! The sidebar TUI: polling, drawing, mouse handling.

use crate::config::{self, Opts};
use crate::term;
use crate::tmux::{State, Tmux};
use std::collections::HashSet;
use std::io::{Bytes, Read, Write};
use std::process::exit;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

static WINCH: AtomicBool = AtomicBool::new(false);
static TERM: AtomicBool = AtomicBool::new(false);

extern "C" fn on_winch(_: libc::c_int) {
    WINCH.store(true, Ordering::Relaxed);
}
extern "C" fn on_term(_: libc::c_int) {
    TERM.store(true, Ordering::Relaxed);
}

/// What a click on a row does.
#[derive(Clone)]
enum Action {
    Session {
        client: String,
        name: String,
    },
    Window {
        client: String,
        session: String,
        idx: i64,
    },
    Pane {
        client: String,
        session: String,
        window: i64,
        id: String,
    },
}

struct Row {
    text: String,
    active: bool,
    head: bool,
    action: Option<Action>,
}

fn row(text: impl Into<String>) -> Row {
    Row {
        text: text.into(),
        active: false,
        head: false,
        action: None,
    }
}

enum Ev {
    Snap(Result<State, String>, String),
    Poke,
    Quit,
}

struct Sections {
    hide_sessions: bool,
    hide_windows: bool,
    hide_panes: bool,
}

/// Ttys of all panes in this sidebar's outer window. The inner tmux client in
/// the work pane has exactly that pane's tty.
fn sibling_ttys(outer: &Tmux) -> HashSet<String> {
    let mut set = HashSet::new();
    if let Ok(p) = std::env::var("TMUX_PANE") {
        if !p.is_empty() {
            if let Ok(out) = outer.run(&["list-panes", "-t", &p, "-F", "#{pane_tty}"]) {
                set.extend(out.split('\n').filter(|l| !l.is_empty()).map(String::from));
            }
        }
    }
    set
}

fn build(sec: &Sections, state: &Option<Result<State, String>>, prefix: &str) -> Vec<Row> {
    let mut r: Vec<Row> = Vec::new();
    if !prefix.is_empty() {
        r.push(Row {
            head: true,
            ..row(format!("Prefix: {prefix}"))
        });
        r.push(row(""));
    }
    let st = match state {
        Some(Ok(st)) => st,
        Some(Err(e)) => {
            r.push(row("tmux server unreachable"));
            r.push(row(e.clone()));
            return r;
        }
        None => {
            r.push(row("tmux server unreachable"));
            r.push(row(""));
            return r;
        }
    };
    let gap = |r: &mut Vec<Row>| {
        if !r.is_empty() {
            r.push(row(""));
        }
    };
    if !sec.hide_sessions {
        r.push(Row {
            head: true,
            ..row("SESSIONS")
        });
        for s in &st.sessions {
            r.push(Row {
                active: s.name == st.cur_sess,
                action: Some(Action::Session {
                    client: st.client.clone(),
                    name: s.name.clone(),
                }),
                ..row(format!(" {}", s.name))
            });
        }
    }
    if !sec.hide_windows {
        gap(&mut r);
        r.push(Row {
            head: true,
            ..row(format!("WINDOWS {}", st.cur_sess))
        });
        for w in st.windows.iter().filter(|w| w.session == st.cur_sess) {
            r.push(Row {
                active: w.index == st.cur_win,
                action: Some(Action::Window {
                    client: st.client.clone(),
                    session: w.session.clone(),
                    idx: w.index,
                }),
                ..row(format!(" {} {}", w.index, w.name))
            });
        }
    }
    if !sec.hide_panes {
        gap(&mut r);
        r.push(Row {
            head: true,
            ..row("PANES")
        });
        for p in st
            .panes
            .iter()
            .filter(|p| p.session == st.cur_sess && p.window == st.cur_win)
        {
            r.push(Row {
                active: p.active,
                action: Some(Action::Pane {
                    client: st.client.clone(),
                    session: p.session.clone(),
                    window: p.window,
                    id: p.id.clone(),
                }),
                ..row(format!(" {} {}", p.index, p.cmd))
            });
        }
    }
    r
}

fn fit(s: &str, w: usize) -> String {
    let mut t: String = s.chars().take(w).collect();
    let n = t.chars().count();
    t.push_str(&" ".repeat(w - n));
    t
}

fn draw(rows: &[Row]) {
    let (w, h) = term::size();
    let mut buf = String::from("\x1b[H");
    for i in 0..h {
        buf.push_str(&format!("\x1b[{};1H", i + 1));
        match rows.get(i) {
            Some(r) => {
                let text = if r.active {
                    let rest: String = r.text.chars().skip(1).collect();
                    format!("*{rest}")
                } else {
                    r.text.clone()
                };
                if r.head {
                    buf.push_str(&format!("\x1b[1m{}\x1b[0m", fit(&text, w)));
                } else {
                    buf.push_str(&fit(&text, w));
                }
            }
            None => buf.push_str(&" ".repeat(w)),
        }
    }
    let mut so = std::io::stdout().lock();
    let _ = so.write_all(buf.as_bytes());
    let _ = so.flush();
}

fn run_action(a: &Action, inner: &Tmux) {
    match a {
        Action::Session { client, name } => inner.switch_session(client, name),
        Action::Window {
            client,
            session,
            idx,
        } => inner.select_window(client, session, *idx),
        Action::Pane {
            client,
            session,
            window,
            id,
        } => inner.select_pane(client, session, *window, id),
    }
}

/// Parse an SGR mouse report after ESC: `[ < b ; x ; y (M|m)`; returns the
/// 1-based row of a left-button press.
fn mouse_press_row<I: Iterator<Item = std::io::Result<u8>>>(it: &mut I) -> Option<usize> {
    if it.next()?.ok()? != b'[' {
        return None;
    }
    let mut seq = Vec::new();
    loop {
        let b = it.next()?.ok()?;
        seq.push(b);
        if b.is_ascii_alphabetic() || b == b'~' {
            break;
        }
        if seq.len() > 32 {
            return None;
        }
    }
    let s = String::from_utf8_lossy(&seq).into_owned();
    if s.len() < 2 || !s.starts_with('<') || !s.ends_with('M') {
        return None; // press only
    }
    let f: Vec<&str> = s[1..s.len() - 1].split(';').collect();
    if f.len() != 3 {
        return None;
    }
    let btn: i64 = f[0].parse().unwrap_or(-1);
    let y: usize = f[2].parse().unwrap_or(0);
    if btn != 0 {
        return None; // left button only
    }
    Some(y)
}

fn input_loop(
    tx: Sender<Ev>,
    table: Arc<Mutex<Vec<Option<Action>>>>,
    inner: Arc<Tmux>,
    outer: Arc<Tmux>,
) {
    let mut it: Bytes<std::io::StdinLock<'static>> = std::io::stdin().lock().bytes();
    while let Some(Ok(b)) = it.next() {
        match b {
            b'q' | 3 => break,
            0x1b => {
                if let Some(y) = mouse_press_row(&mut it) {
                    let action = {
                        let t = table.lock().unwrap();
                        if y >= 1 && y <= t.len() {
                            t[y - 1].clone()
                        } else {
                            None
                        }
                    };
                    if let Some(a) = action {
                        run_action(&a, &inner);
                        // The click also focused this sidebar pane in the outer
                        // tmux; hand focus back to the work pane.
                        if let Ok(p) = std::env::var("TMUX_PANE") {
                            if !p.is_empty() {
                                let _ = outer.run(&["select-pane", "-R", "-t", &p]);
                            }
                        }
                        let _ = tx.send(Ev::Poke);
                    }
                }
            }
            _ => {}
        }
    }
    let _ = tx.send(Ev::Quit);
}

fn cleanup() {
    let mut so = std::io::stdout().lock();
    let _ = so.write_all(b"\x1b[?1006l\x1b[?1000l\x1b[?25h\x1b[?1049l");
    let _ = so.flush();
    term::restore();
}

pub fn run(argv: &[String]) -> ! {
    let Opts {
        inner,
        outer,
        width,
        no_auto_size,
        no_sessions,
        no_windows,
        no_panes,
        rest,
        ..
    } = config::parse(argv, "sidebar");
    let inner = if rest.len() == 1 {
        rest[0].clone()
    } else {
        inner
    }; // legacy positional socket
    if no_sessions && no_windows && no_panes {
        eprintln!("tmux-sidebar: all sections disabled");
        exit(2);
    }
    if width < 1 {
        eprintln!("tmux-sidebar: --width must be positive");
        exit(2);
    }
    let sec = Sections {
        hide_sessions: no_sessions,
        hide_windows: no_windows,
        hide_panes: no_panes,
    };
    let inner = Arc::new(Tmux::new(&inner));
    let outer = Arc::new(Tmux::new(&outer));
    std::env::remove_var("TMUX"); // never target our own server by accident

    if let Err(e) = term::make_raw() {
        eprintln!("stdin is not a terminal: {e}");
        exit(1);
    }
    // Restore the terminal if we ever panic (panic = abort skips destructors).
    std::panic::set_hook(Box::new(|info| {
        cleanup();
        eprintln!("tmux-sidebar: {info}");
    }));
    {
        let mut so = std::io::stdout().lock();
        // alt screen, hide cursor, mouse (press/release + SGR coordinates)
        let _ = so.write_all(b"\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1006h");
        let _ = so.flush();
    }
    unsafe {
        libc::signal(
            libc::SIGWINCH,
            on_winch as extern "C" fn(libc::c_int) as libc::sighandler_t,
        );
        for s in [libc::SIGTERM, libc::SIGHUP, libc::SIGINT] {
            libc::signal(
                s,
                on_term as extern "C" fn(libc::c_int) as libc::sighandler_t,
            );
        }
    }

    // Tag our outer pane (so `resize-pane` finds it) and size it.
    let my_pane = std::env::var("TMUX_PANE").unwrap_or_default();
    if !my_pane.is_empty() {
        outer.tag_sidebar(&my_pane);
        if !no_auto_size {
            outer.auto_size(&my_pane, width);
        }
    }

    let (tx, rx): (Sender<Ev>, Receiver<Ev>) = mpsc::channel();
    let table: Arc<Mutex<Vec<Option<Action>>>> = Arc::new(Mutex::new(Vec::new()));

    // poller
    {
        let (tx, inner, outer) = (tx.clone(), inner.clone(), outer.clone());
        thread::spawn(move || loop {
            let s = inner.snapshot(&sibling_ttys(&outer));
            let p = outer
                .run(&["show-options", "-gv", "prefix"])
                .unwrap_or_default();
            if tx.send(Ev::Snap(s, p)).is_err() {
                return;
            }
            thread::sleep(Duration::from_millis(400));
        });
    }
    // input
    {
        let (tx, table, inner, outer) = (tx.clone(), table.clone(), inner.clone(), outer.clone());
        thread::spawn(move || input_loop(tx, table, inner, outer));
    }

    let mut state: Option<Result<State, String>> = None;
    let mut prefix = String::new();
    let mut dirty = false;
    loop {
        match rx.recv_timeout(Duration::from_millis(100)) {
            Ok(Ev::Snap(s, p)) => {
                state = Some(s);
                prefix = p;
                dirty = true;
            }
            Ok(Ev::Poke) => dirty = true,
            Ok(Ev::Quit) => break,
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => break,
        }
        if TERM.load(Ordering::Relaxed) {
            break;
        }
        if WINCH.swap(false, Ordering::Relaxed) {
            if !no_auto_size && !my_pane.is_empty() {
                outer.auto_size(&my_pane, width);
            }
            dirty = true;
        }
        if dirty {
            dirty = false;
            let rows = build(&sec, &state, &prefix);
            *table.lock().unwrap() = rows.iter().map(|r| r.action.clone()).collect();
            draw(&rows);
        }
    }
    cleanup();
    exit(0);
}
