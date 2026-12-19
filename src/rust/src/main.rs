//! tmux-sidebar: a mouse-driven vertical sidebar listing the sessions, windows
//! and panes of a tmux server, and steering that server on click.

mod config;
mod resize;
mod start;
mod term;
mod tmux;
mod ui;

/// The version lives in one place: `version` in Cargo.toml.
pub fn version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

fn main() {
    let argv: Vec<String> = std::env::args().skip(1).collect();
    match argv.first().map(String::as_str) {
        Some("version") | Some("--version") | Some("-version") => {
            println!("tmux-sidebar {}", version());
        }
        Some("start") => start::run(&argv[1..], false),
        Some("restart") => start::run(&argv[1..], true),
        Some("resize-pane") => resize::run(&argv[1..]),
        Some("sidebar") => ui::run(&argv[1..]),
        _ => ui::run(&argv),
    }
}
