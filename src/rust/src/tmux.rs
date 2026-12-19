//! Talking to one tmux server through the tmux CLI.

use crate::config::sock_args;
use std::collections::HashSet;
use std::process::{Command, Stdio};

/// Printable on purpose: newer tmux escapes control characters in -F output.
pub const SEP: &str = "<|>";

pub struct Tmux {
    args: Vec<String>,
}

impl Tmux {
    pub fn new(socket: &str) -> Tmux {
        Tmux {
            args: sock_args(socket),
        }
    }

    /// Run a tmux command; stdout with trailing newlines trimmed, or Err on failure.
    pub fn run(&self, a: &[&str]) -> Result<String, ()> {
        let out = Command::new("tmux")
            .args(&self.args)
            .args(a)
            .stdin(Stdio::null())
            .stderr(Stdio::null())
            .output()
            .map_err(|_| ())?;
        if !out.status.success() {
            return Err(());
        }
        Ok(String::from_utf8_lossy(&out.stdout)
            .trim_end_matches('\n')
            .to_string())
    }
}

pub struct Session {
    pub name: String,
}

pub struct Window {
    pub session: String,
    pub index: i64,
    pub name: String,
    pub active: bool,
}

pub struct Pane {
    pub id: String,
    pub session: String,
    pub window: i64,
    pub index: i64,
    pub cmd: String,
    pub active: bool,
}

/// A snapshot of the server.
#[derive(Default)]
pub struct State {
    pub sessions: Vec<Session>,
    pub windows: Vec<Window>,
    pub panes: Vec<Pane>,
    /// Controlled client tty ("" when none attached).
    pub client: String,
    /// Session shown by that client.
    pub cur_sess: String,
    /// Active window of `cur_sess`.
    pub cur_win: i64,
}

fn lines(s: &str) -> Vec<&str> {
    if s.is_empty() {
        Vec::new()
    } else {
        s.split('\n').collect()
    }
}

fn int(s: &str) -> i64 {
    s.parse().unwrap_or(0)
}

impl Tmux {
    /// Read the server state. `ttys`, when non-empty, restricts the steerable
    /// client to one whose tty is in the set (the ttys of the outer panes next
    /// to this sidebar), which identifies OUR inner client even when other
    /// terminals are attached to the same inner server. When empty (standalone
    /// sidebar) the most recently active client is used.
    pub fn snapshot(&self, ttys: &HashSet<String>) -> Result<State, String> {
        let mut st = State {
            cur_win: -1,
            ..Default::default()
        };
        let out = self
            .run(&[
                "list-sessions",
                "-F",
                &format!("#{{session_name}}{SEP}#{{session_attached}}"),
            ])
            .map_err(|_| "no tmux server reachable".to_string())?;
        for l in lines(&out) {
            let f: Vec<&str> = l.split(SEP).collect();
            if f.len() < 2 {
                continue;
            }
            st.sessions.push(Session {
                name: f[0].to_string(),
            });
        }
        let fmt = format!(
            "#{{session_name}}{SEP}#{{window_index}}{SEP}#{{window_name}}{SEP}#{{window_active}}"
        );
        for l in lines(
            &self
                .run(&["list-windows", "-a", "-F", &fmt])
                .unwrap_or_default(),
        ) {
            let f: Vec<&str> = l.split(SEP).collect();
            if f.len() < 4 {
                continue;
            }
            st.windows.push(Window {
                session: f[0].into(),
                index: int(f[1]),
                name: f[2].into(),
                active: f[3] == "1",
            });
        }
        let fmt = format!(
            "#{{pane_id}}{SEP}#{{session_name}}{SEP}#{{window_index}}{SEP}#{{pane_index}}{SEP}#{{pane_current_command}}{SEP}#{{pane_active}}"
        );
        for l in lines(
            &self
                .run(&["list-panes", "-a", "-F", &fmt])
                .unwrap_or_default(),
        ) {
            let f: Vec<&str> = l.split(SEP).collect();
            if f.len() < 6 {
                continue;
            }
            st.panes.push(Pane {
                id: f[0].into(),
                session: f[1].into(),
                window: int(f[2]),
                index: int(f[3]),
                cmd: f[4].into(),
                active: f[5] == "1",
            });
        }
        let fmt = format!("#{{client_activity}}{SEP}#{{client_tty}}{SEP}#{{client_session}}");
        let mut best = -1i64;
        for l in lines(&self.run(&["list-clients", "-F", &fmt]).unwrap_or_default()) {
            let f: Vec<&str> = l.split(SEP).collect();
            if f.len() < 3 {
                continue;
            }
            if !ttys.is_empty() && !ttys.contains(f[1]) {
                continue;
            }
            let a = int(f[0]);
            if a > best {
                best = a;
                st.client = f[1].to_string();
                st.cur_sess = f[2].to_string();
            }
        }
        if st.client.is_empty() {
            if let Some(s) = st.sessions.first() {
                st.cur_sess = s.name.clone(); // no client: show the first session
            }
        }
        for w in &st.windows {
            if w.session == st.cur_sess && w.active {
                st.cur_win = w.index;
            }
        }
        st.windows.sort_by_key(|w| w.index);
        st.panes.sort_by_key(|p| p.index);
        Ok(st)
    }

    // Targets: "=" forces an exact session-name match.
    pub fn switch_session(&self, client: &str, session: &str) {
        if !client.is_empty() {
            let _ = self.run(&["switch-client", "-c", client, "-t", &format!("={session}")]);
        }
    }

    pub fn select_window(&self, client: &str, session: &str, idx: i64) {
        let _ = self.run(&["select-window", "-t", &format!("={session}:{idx}")]);
        self.switch_session(client, session);
    }

    pub fn select_pane(&self, client: &str, session: &str, window: i64, id: &str) {
        let _ = self.run(&["select-window", "-t", &format!("={session}:{window}")]);
        let _ = self.run(&["select-pane", "-t", id]);
        self.switch_session(client, session);
    }
}

/// Width the sidebar should have in a window of `ww` columns: the configured
/// fixed width, except that very narrow windows cap it at a quarter of the window.
pub fn sidebar_width(fixed: i64, ww: i64) -> i64 {
    (ww / 4).min(fixed).max(1)
}

impl Tmux {
    /// Mark `pane` as a sidebar so `resize-pane` can find it.
    pub fn tag_sidebar(&self, pane: &str) {
        let _ = self.run(&["set-option", "-p", "-t", pane, "@tmux_sidebar", "1"]);
    }

    /// Resize `pane` (in this, the outer, server) to its sidebar width.
    pub fn auto_size(&self, pane: &str, fixed: i64) {
        let fmt = format!("#{{window_width}}{SEP}#{{pane_width}}");
        let Ok(out) = self.run(&["display-message", "-p", "-t", pane, &fmt]) else {
            return;
        };
        let f: Vec<&str> = out.split(SEP).collect();
        if f.len() != 2 {
            return;
        }
        let want = sidebar_width(fixed, int(f[0]));
        if want != int(f[1]) {
            let _ = self.run(&["resize-pane", "-t", pane, "-x", &want.to_string()]);
        }
    }
}
