# tmux-sidebar

A mouse-driven sidebar for tmux: it lists the sessions, windows and panes of a tmux
server, and clicking an entry switches the server there. `tmux-sidebar start` nests a
"work" tmux inside a "management" tmux, with the sidebar on the left and the work tmux
on the right. Detach from the management tmux and reattach later to the same screen.
Go, stdlib only; Linux, macOS and FreeBSD (shells out to the `tmux` CLI).

![tmux-sidebar demo](assets/demo.gif)

    tmux-sidebar version
    tmux-sidebar resize-pane [--outer SOCKET] [--width N]
    tmux-sidebar [sidebar] [--inner SOCKET] [--outer SOCKET] [--width N] [--no-auto-size] [--no-sessions] [--no-windows] [--no-panes]
    tmux-sidebar start|restart [--inner SOCKET] [--outer SOCKET] [--mgmt-config FILE] [--width N] [--no-auto-size] [--no-*]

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
Creates the management tmux (outer server, session `mgmt`): sidebar on the left,
`tmux attach` to the inner server on the right (created with session `main` if
absent). If the outer session already exists it just attaches. The built-in outer
config (`src/golang/conf/outer.tmux.conf`, embedded in the binary) uses prefix Ctrl+A so the
inner tmux keeps Ctrl+B: `Ctrl+A d` detach, `Ctrl+A q` kill, `Ctrl+A Left/Right` change pane.

`restart` takes the same options as `start`: it kills the `--outer` server (the inner server and its sessions are untouched) and then starts afresh. Run it from outside the outer tmux; from inside it refuses, since it would kill itself.

## Implementations and build
There are two implementations of the same program (same flags, environment variables, behaviour):

| | source | build script | output | size / memory (linux-amd64) |
|---|---|---|---|---|
| Go (released) | `src/golang/` | `./build-golang.sh` | `dist/tmux-sidebar-<os>-<arch>`, `dist/release/` | 2.0 MB binary, ~8 MB resident (~4.5 MB with `GOGC=20 GOMEMLIMIT=3MiB`) |
| Rust | `src/rust/` | `./build-rust.sh` | `dist/rust/tmux-sidebar-<name>` | 0.49 MB static binary, ~0.8 MB resident |

Releases (`dist/release/`, GitHub releases) are currently built from the Go version only.
The version number is shared: `src/golang/VERSION` (the Rust crate reads the same file and its
`Cargo.toml` version must match; the build checks that). The embedded outer tmux config,
`src/golang/conf/outer.tmux.conf`, is shared the same way.

### Go: `./build-golang.sh`
Builds inside a container (docker or podman; no Go needed on the host). Go cross-compiles every
target from the one container; binaries land in `dist/`, each also packed into
`dist/release/tmux-sidebar-vX.Y.Z-<os>-<arch>.tar.gz` with `dist/release/SHA256SUMS`
(`dist/release/` is exactly what a release publishes). It runs gofmt and `go vet` first.

    ./build-golang.sh                    # all 16 targets (about 40 s)
    ./build-golang.sh host               # this machine only -> dist/tmux-sidebar
    ./build-golang.sh linux              # a group: linux, macos (or darwin), freebsd
    ./build-golang.sh linux/arm64 macos/arm64    # individual targets
    ./build-golang.sh -l                 # list targets

Targets: linux amd64, arm64, arm, 386, riscv64, ppc64le, s390x, loong64, mips64le; darwin
amd64, arm64; freebsd amd64, arm64, 386, arm, riscv64. Overrides: `CONTAINER_ENGINE`, `GO_IMAGE`.
With Go installed: `cd src/golang && go build -o ../../dist/tmux-sidebar .`.

### Rust: `./build-rust.sh`
Builds every target from **one** container (`src/rust/Dockerfile`: Rust + zig as cross linker +
cargo-zigbuild; built automatically on first use, `REBUILD_IMAGE=1` to rebuild). Targets are
listed in `src/rust/targets.txt`; it runs `cargo fmt --check` first. The first run needs network
(builder image, the `libc` crate); downloads are cached in `.cache/rust/`.

    ./build-rust.sh                      # all 19 targets
    ./build-rust.sh host                 # this machine only
    ./build-rust.sh static               # groups: linux static gnu macos|darwin freebsd
    ./build-rust.sh linux-arm64 darwin-arm64     # individual targets by output name
    ./build-rust.sh -l                   # list targets

Targets: linux static (musl) amd64, arm64, armv7, armv6, 386, riscv64, ppc64le, loong64; linux
dynamic (glibc, built against glibc 2.17, riscv64 2.27) `-gnu` for amd64, arm64, armv7, 386,
riscv64, s390x; darwin amd64, arm64; freebsd amd64, arm64, 386. Static musl binaries run on any
Linux; `-gnu` ones need a system glibc. With Rust installed: `cd src/rust && cargo build --release`.

Layout: `src/golang/` Go module (code, `VERSION`, embedded `conf/`), `src/rust/` Rust crate,
`dist/` build output (git-ignored), `.cache/` build caches (git-ignored), `demo/` demo
recording, `assets/` README media, `.github/workflows/` CI.

## Demo recording
`demo/demo.sh` drives a scripted session (click through sessions, windows and panes, detach
from the management tmux with Ctrl+A d, reattach to the same screen) and records it with
asciinema, then renders a GIF with agg. Captions appear on the bottom line. Everything runs
in a container with its own tmux servers, so nothing on the host is touched:

    docker build -f demo/Dockerfile -t tmux-sidebar-demo .
    docker run --rm -t -v "$PWD/demo/out:/out" tmux-sidebar-demo    # -> demo/out/demo.cast, demo.gif

The run takes about a minute. The `-t` is needed so asciinema has a terminal.

## Releasing

The version lives in **one place**: the `src/golang/VERSION` file (currently `0.1.0`; the Rust crate reads it too).
It is embedded in the binary (`tmux-sidebar version`). The release tag must be `v` + that
number, and the release workflow fails if they differ.

Also refresh `assets/demo.gif` if the UI changed:
`cp demo/out/demo.gif assets/demo.gif` after re-running the demo.

    # 1. bump the version
    echo 0.2.0 > src/golang/VERSION
    sed -i 's/^version = "[^"]*"/version = "0.2.0"/' src/rust/Cargo.toml   # keep Cargo.toml in step
    git add src/golang/VERSION src/rust/Cargo.toml
    git commit -m "Release 0.2.0"

    # 2. build check: pushing to the publish branch runs .github/workflows/build.yml
    git push origin HEAD:publish

    # 3. release: pushing a v* tag runs .github/workflows/release.yml
    git tag v0.2.0
    git push origin v0.2.0

Both workflows run `./build-golang.sh`, so CI builds the same 16 targets as a local build (edit the
target lists at the top of `build-golang.sh` to change them); `build.yml` also runs `./build-rust.sh`. The release workflow attaches everything in `dist/release/` (one `tar.gz` per target plus `SHA256SUMS`) to
a new GitHub release with generated notes. To redo a bad release, delete the release and the tag
(`git push origin :refs/tags/v0.2.0`, `git tag -d v0.2.0`), fix, and tag again.

Workflows: `build.yml` (push to `publish`: gofmt, vet, build all targets, upload artifacts) and
`release.yml` (push of tag `v*`: the same, then publish `dist/release/`).

## Platforms
Linux, macOS and FreeBSD (see Build for the architecture list).
The only OS-specific code is raw-mode and terminal-size handling: `src/golang/term_linux.go` and
`src/golang/term_bsd.go` (darwin, freebsd). The Rust version uses the `libc` crate for this, so
it has no per-OS files. tmux itself is needed on the machine running the sidebar
(`brew install tmux`, `pkg install tmux`). The macOS and FreeBSD builds are cross-compiled and
compile-checked only; they have not been run on those systems. Windows is not supported.
