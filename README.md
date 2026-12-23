# tmux-sidebar

A mouse-driven sidebar for tmux: it lists the sessions, windows and panes of a tmux
server, and clicking an entry switches the server there. `tmux-sidebar start` nests a
"work" tmux inside a "management" tmux, with the sidebar on the left and the work tmux
on the right. Detach from the management tmux and reattach later to the same screen.
Written in Rust (one dependency, `libc`); Linux, macOS and FreeBSD. It shells out to the `tmux` CLI.

![tmux-sidebar demo](assets/demo.gif)

    tmux-sidebar version
    tmux-sidebar resize-pane [--outer SOCKET] [--width N]
    tmux-sidebar [sidebar] [--inner SOCKET] [--outer SOCKET] [--width N] [--no-auto-size] [--no-sessions] [--no-windows] [--no-panes]
    tmux-sidebar start [-n|--new] [--inner SOCKET] [--outer SOCKET] [--mgmt-config FILE] [--width N] [--no-auto-size] [--no-*]
    tmux-sidebar restart [--inner SOCKET] [--outer SOCKET] [--mgmt-config FILE] [--width N] [--no-auto-size] [--no-*]

SOCKET is a tmux socket name (`-L`), or a path (`-S`) if it contains a slash.

| flag            | env                  | default                      |
|-----------------|----------------------|------------------------------|
| --inner         | TMUXSB_INNER         | default                      |
| --outer         | TMUXSB_OUTER         | mgmt (sidebar: shows its prefix) |
| --mgmt-config   | TMUXSB_MGMT_CONFIG   | built-in, copied to a temp file (start only) |
| --width         | TMUXSB_WIDTH         | 12 (fixed sidebar width) |
| --no-auto-size  | TMUXSB_NO_AUTO_SIZE  | false (sidebar keeps its width automatically) |
| --no-sessions   | TMUXSB_NO_SESSIONS   | false                        |
| --no-windows    | TMUXSB_NO_WINDOWS    | false                        |
| --no-panes      | TMUXSB_NO_PANES      | false                        |

Precedence: flag > environment > default. Booleans accept 1/true/0/false.

## sidebar
- Sessions: click to switch the inner server's client to it.
- Windows: windows of the session the client is on; click to select.
- Panes: panes of the client's current window; click to focus.
- The top line shows the outer server's prefix key (read live from `--outer`; hidden if that server is not running).
- Selected entries are marked with `*`. Lists re-poll every 400 ms. `q` / Ctrl-C quits.
- **Width:** `--width` (default 12) is the sidebar's fixed width. Unless `--no-auto-size` is given,
  the sidebar keeps its outer pane at exactly that width whenever the terminal is resized (on very
  narrow terminals it is capped at a quarter of the window, so the work pane keeps some room).
  Dragging the pane border therefore snaps back; use `--no-auto-size` if you want to size it by hand.
- `resize-pane` does that sizing once, on demand, for the sidebar pane(s) of `--outer`:
  `tmux-sidebar resize-pane --outer mgmt --width 20`. Every running sidebar tags its pane
  (`@tmux_sidebar`) so it can be found; it fails if no sidebar is running.
- With several clients on the inner server, the most recently active one is steered.

## start / restart

Run `start` and `restart` from a terminal outside tmux. To wrap a running
session, detach first with your tmux prefix followed by `d`, then run
`tmux-sidebar start` from that terminal. For a non-default server, pass its
socket name or path with `--inner`.

Creates the management tmux (outer server, session `mgmt`): sidebar on the left,
`tmux attach` to the inner server on the right (created with session `main` if
absent). If the outer session already exists it just attaches. The built-in outer
config (`src/rust/conf/outer.tmux.conf`, embedded in the binary) uses prefix Ctrl+A so the
inner tmux keeps Ctrl+B: `Ctrl+A d` detach, `Ctrl+A q` kill, `Ctrl+A Left/Right` change pane.

`tmux-sidebar start -n` (or `--new`) generates a fresh outer socket name
in place of `--outer` and prints it before attaching. To reattach after
detaching, run `tmux-sidebar start --outer NAME` with the printed name.

### Shift+Enter in Claude Code and Codex

With tmux 3.5 or later, the outer tmux forwards Shift+Enter in CSI-u format.
When creating the outer session, tmux-sidebar binds Shift+Enter on the inner
server to send that same sequence to the focused application, including in
existing panes using legacy keyboard mode. This replaces any Shift+Enter
binding in the inner server's root key table and also applies to direct
clients of that server.

Ghostty (`TERM=xterm-ghostty` or `ghostty`) and code-gty (default
`TERM=xterm-256color`) support extended keys with their default settings.
If Ghostty has a custom Shift+Enter binding, remove it or set
`keybind = shift+enter=csi:13;2u` to send Shift+Enter explicitly.
For Kitty, use `map shift+enter send_text all \x1b[13;2u` if needed.

With `--mgmt-config`, copy the extended-key settings from
`src/rust/conf/outer.tmux.conf` and remove any old
`bind -n S-Enter send-keys C-j` from the outer config. Remove that binding
from your personal tmux config as well if you reload it on the inner server.
Run the updated `tmux-sidebar restart` from outside the outer tmux to apply
the change to existing sessions.

Clipboard: before every attach, `start` sets `set-clipboard on`, the `clipboard` terminal
feature and `allow-passthrough` on the outer server (also with `--mgmt-config`), so OSC 52
from the inner tmux reaches your terminal. This lets any program in a pane that gets that
far write your clipboard. For programs running *inside* the inner tmux, the inner server
also needs `set -s set-clipboard on` (and `set -g allow-passthrough on` if they wrap
OSC 52 for tmux); tmux-sidebar does not change the inner server's clipboard options.

`restart` takes the same options as `start`. It recreates the `--outer` server and keeps the inner server and its sessions running.

## Shell variant

`src/sh/tmux-sidebar.sh` is a single-file POSIX `sh` + `awk` port with the same
subcommands, options and environment variables. It needs only `tmux`, `awk`,
`stty`, `dd`, `cmp` and `mktemp`; copy it anywhere and run it. Tested with dash,
bash (also `--posix`) and busybox ash, using gawk, mawk, nawk and busybox awk.
Caveats: the sidebar polls (about 0.4 s) like the Rust one, but spawns a few
processes per tick; awk may truncate long non-ASCII names mid-character; the
`TMUXSB_VERSION` in the script must equal `src/rust/Cargo.toml` (`build.sh` refuses to build otherwise). Releases include it as `tmux-sidebar.sh`.

## Build
`./build.sh` builds every target from **one** container (`src/rust/Dockerfile`: Rust + zig as
cross linker + cargo-zigbuild; the image is built on first use, `REBUILD_IMAGE=1` to rebuild).
Targets are listed in `src/rust/targets.txt`. It runs `cargo fmt --check` first. The first run needs
network (builder image, the `libc` crate); downloads are cached in `.cache/rust/`.

    ./build.sh                      # all 19 targets
    ./build.sh host                 # this machine only
    ./build.sh static               # groups: linux static gnu macos|darwin freebsd
    ./build.sh linux-arm64 darwin-arm64     # individual targets by name
    ./build.sh --debug [targets]    # unstripped build (symbols + line tables)
    ./build.sh -l                   # list targets

| output | what |
|---|---|
| `build/release/tmux-sidebar-<name>` | the stripped binaries |
| `dist/release/tmux-sidebar-vX.Y.Z-<name>.tar.gz`, `tmux-sidebar.sh`, `SHA256SUMS` | release files: exactly what a release publishes (`tmux-sidebar.sh` is the sh variant, uncompressed) |
| `build/debug/tmux-sidebar-<name>` | with `--debug`: unstripped binaries |
| `dist/debug/tmux-sidebar-vX.Y.Z-<name>-debug.tar.gz`, `SHA256SUMS` | with `--debug`: archives of those |

Each archive holds the binary (always named `tmux-sidebar`) and this README. `build/`, `dist/` and
`.cache/` are git-ignored.

Targets: linux static (musl) amd64, arm64, armv7, armv6, 386, riscv64, ppc64le, loong64; linux
dynamic (glibc, built against glibc 2.17, riscv64 2.27) `-gnu` for amd64, arm64, armv7, 386,
riscv64, s390x; darwin amd64, arm64; freebsd amd64, arm64, 386. Linux names without `-gnu` are fully
static and run on any Linux; `-gnu` ones need a system glibc; macOS and FreeBSD binaries always use the
system libc. A static linux-amd64 binary is about 0.5 MB and uses roughly 0.8 MB of memory while running.
With Rust installed: `cd src/rust && cargo build --release`.

Layout: `src/rust/` the crate (code, `conf/` embedded outer tmux config, `targets.txt`, builder
`Dockerfile`), `build/` and `dist/` outputs, `.cache/` build caches, `demo/` demo recording,
`assets/` README media, `.github/workflows/` CI.

## Demo recording
`demo/demo.sh` drives a scripted session (click through sessions, windows and panes, detach
from the management tmux with Ctrl+A d, reattach to the same screen) and records it with
asciinema, then renders a GIF with agg. Captions appear on the bottom line. Everything runs
in a container with its own tmux servers, so nothing on the host is touched:

    docker build -f demo/Dockerfile -t tmux-sidebar-demo .
    docker run --rm -t -v "$PWD/demo/out:/out" tmux-sidebar-demo    # -> demo/out/demo.cast, demo.gif

The run takes about a minute. The `-t` is needed so asciinema has a terminal.

## Releasing

The release version is `version` in `src/rust/Cargo.toml`. It is compiled into the binary
(`tmux-sidebar version`) and used for the archive names. `Cargo.lock` and the shell variant
record it too, so change it with `./bump-version.sh`. The release tag must be `v` + that number,
and the release workflow fails if they differ.

Also refresh `assets/demo.gif` if the UI changed:
`cp demo/out/demo.gif assets/demo.gif` after re-running the demo.

    # 1. bump the version: major, minor, patch or an explicit X.Y.Z
    ./bump-version.sh 0.2.0
    git add src/rust/Cargo.toml src/rust/Cargo.lock src/sh/tmux-sidebar.sh
    git commit -m "Release 0.2.0"

    # 2. build check: pushing to the publish branch runs .github/workflows/build.yml
    git push origin HEAD:publish

    # 3. release: pushing a v* tag runs .github/workflows/release.yml
    git tag v0.2.0
    git push origin v0.2.0

Both workflows run `./build.sh`, so CI builds the same 19 targets as a local build (edit
`src/rust/targets.txt` to change them). The release workflow attaches everything in `dist/release/`
(one `tar.gz` per target plus `SHA256SUMS`) to a new GitHub release with generated notes. To redo a
bad release, delete the release and the tag (`git push origin :refs/tags/v0.2.0`, `git tag -d v0.2.0`),
fix, and tag again.

Workflows: `build.yml` (push to `publish`: build all targets, upload the binaries) and `release.yml`
(push of tag `v*`: the same, then publish `dist/release/`).

## Platforms
Linux, macOS and FreeBSD (see Build for the architecture list).
Terminal raw mode and size come from the `libc` crate, so there are no per-OS source files. tmux
itself is needed on the machine running the sidebar (`brew install tmux`, `pkg install tmux`). The
macOS and FreeBSD builds are cross-compiled only; they have not been run on those systems. Windows
is not supported.
