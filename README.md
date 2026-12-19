# tmux-sidebar

A mouse-driven sidebar for tmux: it lists the sessions, windows and panes of a tmux
server, and clicking an entry switches the server there. `tmux-sidebar start` nests a
"work" tmux inside a "management" tmux, with the sidebar on the left and the work tmux
on the right. Detach from the management tmux and reattach later to the same screen.
Go, stdlib only, Linux (shells out to the `tmux` CLI).

![tmux-sidebar demo](assets/demo.gif)

    tmux-sidebar version
    tmux-sidebar [sidebar] [--inner SOCKET] [--no-sessions] [--no-windows] [--no-panes]
    tmux-sidebar start|restart [--inner SOCKET] [--outer SOCKET] [--mgmt-config FILE] [--width N] [--no-*]

SOCKET is a tmux socket name (`-L`), or a path (`-S`) if it contains a slash.

| flag            | env                  | default                      |
|-----------------|----------------------|------------------------------|
| --inner         | TMUXSB_INNER         | default                      |
| --outer         | TMUXSB_OUTER         | mgmt (sidebar: shows its prefix) |
| --mgmt-config   | TMUXSB_MGMT_CONFIG   | built-in, copied to a temp file (start only) |
| --width         | TMUXSB_WIDTH         | 12 (start only)              |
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
- With several clients on the inner server, the most recently active one is steered.

## start / restart
Creates the management tmux (outer server, session `mgmt`): sidebar on the left,
`tmux attach` to the inner server on the right (created with session `main` if
absent). If the outer session already exists it just attaches. The built-in outer
config (`conf/outer.tmux.conf`, embedded in the binary) uses prefix Ctrl+A so the
inner tmux keeps Ctrl+B: `Ctrl+A d` detach, `Ctrl+A q` kill, `Ctrl+A Left/Right` change pane.

`restart` takes the same options as `start`: it kills the `--outer` server (the inner server and its sessions are untouched) and then starts afresh. Run it from outside the outer tmux; from inside it refuses, since it would kill itself.

## Build
`./build.sh` builds inside a container (docker or podman; no Go needed on the host) and writes
`./tmux-sidebar`. It runs gofmt and `go vet` first. `GOARCH=arm64 ./build.sh` cross-builds
`./tmux-sidebar-linux-arm64`. Overrides: `CONTAINER_ENGINE`, `GO_IMAGE`.
With Go installed, `go build -o tmux-sidebar .` also works.

## Demo recording
`demo/demo.sh` drives a scripted session (click through sessions, windows and panes, detach
from the management tmux with Ctrl+A d, reattach to the same screen) and records it with
asciinema, then renders a GIF with agg. Captions appear on the bottom line. Everything runs
in a container with its own tmux servers, so nothing on the host is touched:

    docker build -f demo/Dockerfile -t tmux-sidebar-demo .
    docker run --rm -t -v "$PWD/demo/out:/out" tmux-sidebar-demo    # -> demo/out/demo.cast, demo.gif

The run takes about a minute. The `-t` is needed so asciinema has a terminal.

## Releasing

The version lives in **one place**: the `VERSION` file at the repo root (currently `0.1.0`).
It is embedded in the binary (`tmux-sidebar version`). The release tag must be `v` + that
number, and the release workflow fails if they differ.

Also refresh `assets/demo.gif` if the UI changed:
`cp demo/out/demo.gif assets/demo.gif` after re-running the demo.

    # 1. bump the version
    echo 0.2.0 > VERSION
    git add VERSION
    git commit -m "Release 0.2.0"

    # 2. build check: pushing to the publish branch runs .github/workflows/build.yml
    git push origin HEAD:publish

    # 3. release: pushing a v* tag runs .github/workflows/release.yml
    git tag v0.2.0
    git push origin v0.2.0

The release workflow builds static linux/amd64 and linux/arm64 binaries, packs them as
`tmux-sidebar-vX.Y.Z-linux-<arch>.tar.gz` with a `SHA256SUMS` file, and creates the GitHub
release with generated notes. To redo a bad release, delete the release and the tag
(`git push origin :refs/tags/v0.2.0`, `git tag -d v0.2.0`), fix, and tag again.

Workflows: `build.yml` (push to `publish`: gofmt, vet, build both arches, upload artifacts)
and `release.yml` (push of tag `v*`: same checks, then release).
