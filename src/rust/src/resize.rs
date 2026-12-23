//! `resize-pane`: resize every sidebar pane of the outer tmux once.

use crate::config;
use crate::tmux::{sidebar_width, Tmux, SEP};
use std::process::exit;

pub fn run(argv: &[String]) -> ! {
    let o = config::parse(argv, "resize-pane");
    if o.width < 1 {
        eprintln!("tmux-sidebar resize-pane: --width must be positive");
        exit(2);
    }
    let t = Tmux::new(&o.outer);
    let fmt =
        format!("#{{pane_id}}{SEP}#{{window_width}}{SEP}#{{pane_width}}{SEP}#{{@tmux_sidebar}}");
    let Ok(out) = t.run(&["list-panes", "-a", "-F", &fmt]) else {
        eprintln!("tmux-sidebar resize-pane: no tmux server reachable on the outer socket");
        exit(1);
    };
    let mut n = 0;
    for l in out.split('\n').filter(|l| !l.is_empty()) {
        let f: Vec<&str> = l.split(SEP).collect();
        if f.len() != 4 || f[3] != "1" {
            continue;
        }
        n += 1;
        let ww: i64 = f[1].parse().unwrap_or(0);
        let pw: i64 = f[2].parse().unwrap_or(0);
        let want = sidebar_width(o.width, ww);
        if want != pw {
            let _ = t.run(&["resize-pane", "-t", f[0], "-x", &want.to_string()]);
        }
        println!("{}: {} -> {} columns", f[0], pw, want);
    }
    if n == 0 {
        eprintln!("tmux-sidebar resize-pane: no sidebar pane found in the outer server (a running sidebar tags its pane)");
        exit(1);
    }
    exit(0);
}
