//! `start` / `restart`: build (or re-attach to) the management tmux.

use crate::config::{self, sock_args};
use crate::term;
use std::fs::OpenOptions;
use std::io::{ErrorKind, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{exit, Command, Stdio};

/// Built-in outer tmux config, embedded in the binary.
const DEFAULT_OUTER_CONF: &str = include_str!("../conf/outer.tmux.conf");
const OUTER_SESSION: &str = "mgmt";

fn die(msg: &str) -> ! {
    eprintln!("tmux-sidebar start: {msg}");
    exit(1);
}

/// Run tmux quietly and report success (for existence probes).
fn quiet_ok(args: &[String]) -> bool {
    match Command::new("tmux")
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
    {
        Ok(s) => s.success(),
        Err(e) if e.kind() == ErrorKind::NotFound => die("tmux not found in PATH"),
        Err(_) => false,
    }
}

fn tmux_ok(args: &[String]) -> Result<(), String> {
    match Command::new("tmux")
        .args(args)
        .stdin(Stdio::null())
        .status()
    {
        Ok(s) if s.success() => Ok(()),
        Ok(s) => Err(format!("exit status {}", s.code().unwrap_or(-1))),
        Err(e) => Err(e.to_string()),
    }
}

fn args(parts: &[&[String]], tail: &[&str]) -> Vec<String> {
    let mut v: Vec<String> = parts.iter().flat_map(|p| p.iter().cloned()).collect();
    v.extend(tail.iter().map(|s| s.to_string()));
    v
}

/// Make the outer server forward the clipboard to the terminal. Set at run time,
/// before attaching, so it also covers --mgmt-config and a running server.
/// Failures are ignored: older tmux lacks some of these.
fn pass_clipboard(out: &[String]) {
    for opt in [
        // accept OSC 52 from the panes and forward it
        ["set-clipboard", "on"],
        // assume the terminal takes OSC 52; a fixed index never piles up
        ["terminal-features[100]", "*:clipboard"],
        // DCS-wrapped sequences; "all" (tmux 3.4+) includes hidden panes
        ["allow-passthrough", "on"],
        ["allow-passthrough", "all"],
    ] {
        quiet_ok(&args(&[out], &["set-option", "-s", "-g", opt[0], opt[1]]));
    }
}

fn temp_conf() -> std::io::Result<PathBuf> {
    let dir = std::env::temp_dir();
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.subsec_nanos())
        .unwrap_or(0);
    for i in 0..100 {
        let p = dir.join(format!(
            "tmuxsb-outer-{}-{}-{}.conf",
            std::process::id(),
            nanos,
            i
        ));
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&p)
        {
            Ok(mut f) => {
                f.write_all(DEFAULT_OUTER_CONF.as_bytes())?;
                return Ok(p);
            }
            Err(e) if e.kind() == ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
    }
    Err(std::io::Error::new(
        ErrorKind::AlreadyExists,
        "no free temp name",
    ))
}

pub fn run(argv: &[String], restart: bool) -> ! {
    let o = config::parse(argv, true);
    if o.no_sessions && o.no_windows && o.no_panes {
        die("all sections disabled");
    }
    if o.width < 1 {
        die("--width must be positive");
    }
    let exe = std::env::current_exe().unwrap_or_else(|e| die(&e.to_string()));
    let (inn, out) = (sock_args(&o.inner), sock_args(&o.outer));
    let target = format!("={OUTER_SESSION}");

    if restart {
        // Killing the outer server from inside it would kill this process too.
        let probe = Command::new("tmux")
            .args(&out)
            .args(["display-message", "-p", "#{socket_path}"])
            .stdin(Stdio::null())
            .stderr(Stdio::null())
            .output();
        if let Ok(p) = probe {
            if p.status.success() {
                let sock = String::from_utf8_lossy(&p.stdout).trim().to_string();
                let cur = std::env::var("TMUX").unwrap_or_default();
                let cur = cur.split(',').next().unwrap_or("");
                if !cur.is_empty() && cur == sock {
                    die("run restart from outside the outer tmux (detach first: prefix d)");
                }
            }
        }
        quiet_ok(&args(&[&out], &["kill-server"])); // fine if it was not running
    }
    std::env::remove_var("TMUX"); // allow launching from inside another tmux

    let attach = || -> ! {
        pass_clipboard(&out);
        let e = Command::new("tmux")
            .args(&out)
            .args(["attach", "-t", &target])
            .exec();
        die(&e.to_string())
    };
    if quiet_ok(&args(&[&out], &["has-session", "-t", &target])) {
        attach();
    }

    // Ensure the inner server has a session for the sidebar to show.
    if !quiet_ok(&args(&[&inn], &["has-session"])) {
        if let Err(e) = tmux_ok(&args(&[&inn], &["new-session", "-d", "-s", "main"])) {
            die(&format!("cannot start inner tmux: {e}"));
        }
    }

    // Outer config: the user's file, or the built-in one copied to a temp file.
    let (cfg, is_temp) = if o.mgmt_config.is_empty() {
        match temp_conf() {
            Ok(p) => (p.to_string_lossy().into_owned(), true),
            Err(e) => die(&e.to_string()),
        }
    } else {
        if let Err(e) = std::fs::metadata(&o.mgmt_config) {
            die(&e.to_string());
        }
        (o.mgmt_config.clone(), false)
    };
    let cleanup = |ok: bool, msg: &str| {
        if is_temp {
            let _ = std::fs::remove_file(&cfg);
        }
        if !ok {
            die(msg);
        }
    };

    // Create at the real terminal size so the width is not rescaled on attach.
    let (cols, rows) = term::size();

    // Right pane: inner tmux (argv form, no shell; TMUX unset so it is not "nested").
    let (cols_s, rows_s) = (cols.to_string(), rows.to_string());
    let mut create = args(
        &[&["-f".to_string(), cfg.clone()], &out],
        &[
            "new-session",
            "-d",
            "-x",
            &cols_s,
            "-y",
            &rows_s,
            "-s",
            OUTER_SESSION,
            "env",
            "-u",
            "TMUX",
            "tmux",
        ],
    );
    create.extend(inn.iter().cloned());
    create.push("attach".into());
    if let Err(e) = tmux_ok(&create) {
        cleanup(false, &format!("cannot create outer session: {e}"));
    }

    // Left pane: the sidebar.
    let width = o.width.to_string();
    let pane_target = format!("{target}:");
    let exe_s = exe.to_string_lossy().into_owned();
    let mut split = args(
        &[&out],
        &[
            "split-window",
            "-hb",
            "-l",
            &width,
            "-t",
            &pane_target,
            &exe_s,
            "sidebar",
            "--inner",
            &o.inner,
            "--outer",
            &o.outer,
            "--width",
            &width,
        ],
    );
    for (on, f) in [
        (o.no_auto_size, "--no-auto-size"),
        (o.no_sessions, "--no-sessions"),
        (o.no_windows, "--no-windows"),
        (o.no_panes, "--no-panes"),
    ] {
        if on {
            split.push(f.into());
        }
    }
    if let Err(e) = tmux_ok(&split) {
        cleanup(false, &format!("cannot create sidebar pane: {e}"));
    }
    let _ = tmux_ok(&args(&[&out], &["select-pane", "-R", "-t", &pane_target]));
    // The server has read the config by now; the temp file can go.
    cleanup(true, "");
    attach();
}
