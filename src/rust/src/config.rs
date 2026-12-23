//! Options: flag > environment (TMUXSB_*) > default.

use std::process::exit;

pub struct Opts {
    pub inner: String,
    pub outer: String,
    pub new_outer: bool,
    pub mgmt_config: String,
    pub width: i64,
    pub no_auto_size: bool,
    pub no_sessions: bool,
    pub no_windows: bool,
    pub no_panes: bool,
    /// Non-flag arguments left over.
    pub rest: Vec<String>,
}

pub fn usage() {
    eprintln!(
        "usage:
  tmux-sidebar version
  tmux-sidebar resize-pane [--outer SOCKET] [--width N]
  tmux-sidebar [sidebar] [--inner SOCKET] [--outer SOCKET] [--width N] [--no-auto-size] [--no-sessions] [--no-windows] [--no-panes]
  tmux-sidebar start [-n|--new] [--inner SOCKET] [--outer SOCKET] [--mgmt-config FILE] [--width N] [--no-auto-size]
                     [--no-sessions] [--no-windows] [--no-panes]
  tmux-sidebar restart [--inner SOCKET] [--outer SOCKET] [--mgmt-config FILE] [--width N] [--no-auto-size]
                     [--no-sessions] [--no-windows] [--no-panes]

SOCKET is a tmux socket name (-L), or a socket path (-S) if it contains a slash.
Defaults: --inner default, --outer mgmt, --width 12.
--width is the sidebar's fixed width: unless --no-auto-size is given, the sidebar
keeps its pane at exactly that width as the terminal is resized (on very narrow terminals
it is capped at a quarter of the window). resize-pane does that once, for the sidebar
pane(s) of --outer.
The socket, config, and sidebar options have environment variables (e.g. TMUXSB_INNER,
TMUXSB_MGMT_CONFIG, TMUXSB_WIDTH, TMUXSB_NO_PANES). Precedence: flag > env > default.

sidebar (default) controls the --inner server; click a session/window/pane to
switch there; q or Ctrl-C quits.
restart kills the --outer server (the inner one is untouched), then does start.
start launches the management tmux (--outer): sidebar left, \"tmux attach\" to the
--inner server right. Without --mgmt-config the built-in outer config is used.
Use -n or --new to generate an outer socket name in place of --outer."
    );
}

fn env(name: &str) -> Option<String> {
    std::env::var(format!("TMUXSB_{name}"))
        .ok()
        .filter(|v| !v.is_empty())
}

fn env_str(name: &str, def: &str) -> String {
    env(name).unwrap_or_else(|| def.to_string())
}

/// Same accepted spellings as Go's strconv.ParseBool.
pub fn parse_bool(s: &str) -> Option<bool> {
    match s {
        "1" | "t" | "T" | "TRUE" | "true" | "True" => Some(true),
        "0" | "f" | "F" | "FALSE" | "false" | "False" => Some(false),
        _ => None,
    }
}

fn env_bool(name: &str, def: bool) -> bool {
    env(name).and_then(|v| parse_bool(&v)).unwrap_or(def)
}

fn env_int(name: &str, def: i64) -> i64 {
    env(name).and_then(|v| v.parse().ok()).unwrap_or(def)
}

fn fail(msg: &str) -> ! {
    eprintln!("{msg}");
    usage();
    exit(2);
}

/// Management commands accept --mgmt-config. Only start accepts --new.
pub fn parse(argv: &[String], command: &str) -> Opts {
    let mut o = Opts {
        inner: env_str("INNER", "default"),
        outer: env_str("OUTER", "mgmt"),
        new_outer: false,
        mgmt_config: env_str("MGMT_CONFIG", ""),
        width: env_int("WIDTH", 12),
        no_auto_size: env_bool("NO_AUTO_SIZE", false),
        no_sessions: env_bool("NO_SESSIONS", false),
        no_windows: env_bool("NO_WINDOWS", false),
        no_panes: env_bool("NO_PANES", false),
        rest: Vec::new(),
    };
    let mut i = 0;
    while i < argv.len() {
        let a = &argv[i];
        if a == "--" {
            o.rest = argv[i + 1..].to_vec();
            break;
        }
        if !a.starts_with('-') || a == "-" {
            o.rest = argv[i..].to_vec();
            break;
        }
        let body = a
            .strip_prefix("--")
            .or_else(|| a.strip_prefix('-'))
            .unwrap_or(a);
        let (name, inline) = match body.split_once('=') {
            Some((n, v)) => (n, Some(v.to_string())),
            None => (body, None),
        };
        if matches!(name, "h" | "help") {
            usage();
            exit(0);
        }
        let name = if command == "start" && name == "n" {
            "new"
        } else {
            name
        };
        let is_bool = matches!(
            name,
            "no-auto-size" | "no-sessions" | "no-windows" | "no-panes"
        ) || (command == "start" && name == "new");
        let is_str = matches!(name, "inner" | "outer")
            || (matches!(command, "start" | "restart") && name == "mgmt-config");
        let is_int = name == "width";
        if !(is_bool || is_str || is_int) {
            fail(&format!("flag provided but not defined: -{name}"));
        }
        let value = if is_bool && inline.is_none() {
            None
        } else if let Some(v) = inline {
            Some(v)
        } else {
            i += 1;
            match argv.get(i) {
                Some(v) => Some(v.clone()),
                None => fail(&format!("flag needs an argument: -{name}")),
            }
        };
        match name {
            "new" | "no-auto-size" | "no-sessions" | "no-windows" | "no-panes" => {
                let b = match &value {
                    None => true,
                    Some(v) => parse_bool(v).unwrap_or_else(|| {
                        fail(&format!("invalid boolean value {v:?} for -{name}"))
                    }),
                };
                match name {
                    "new" => o.new_outer = b,
                    "no-auto-size" => o.no_auto_size = b,
                    "no-sessions" => o.no_sessions = b,
                    "no-windows" => o.no_windows = b,
                    _ => o.no_panes = b,
                }
            }
            "inner" => o.inner = value.unwrap(),
            "outer" => o.outer = value.unwrap(),
            "mgmt-config" => o.mgmt_config = value.unwrap(),
            _ => {
                let v = value.unwrap();
                o.width = v
                    .parse()
                    .unwrap_or_else(|_| fail(&format!("invalid value {v:?} for flag -width")));
            }
        }
        i += 1;
    }
    o
}

/// tmux server-selection arguments for a socket name or path.
pub fn sock_args(s: &str) -> Vec<String> {
    if s.contains('/') {
        vec!["-S".into(), s.into()]
    } else {
        vec!["-L".into(), s.into()]
    }
}
