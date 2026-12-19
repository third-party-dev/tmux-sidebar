#!/bin/sh
# Build tmux-sidebar for many targets from ONE container (rust + zig +
# cargo-zigbuild; see src/rust/Dockerfile).
#
#   ./build.sh                  every target in src/rust/targets.txt
#   ./build.sh host             this machine only
#   ./build.sh linux            a group: linux, static, gnu, macos|darwin, freebsd
#   ./build.sh linux-arm64 darwin-arm64   individual targets, by name
#   ./build.sh --debug [...]    unstripped binaries (symbol + line tables)
#   ./build.sh -l               list targets
#
# Outputs:
#   build/release/tmux-sidebar-<name>                          binaries (stripped)
#   dist/release/tmux-sidebar-v<VERSION>-<name>.tar.gz         release archives
#   dist/release/tmux-sidebar.sh                               the POSIX sh variant, as is (release only)
#   dist/release/SHA256SUMS
# With --debug (symbols kept):
#   build/debug/tmux-sidebar-<name>
#   dist/debug/tmux-sidebar-v<VERSION>-<name>-debug.tar.gz, dist/debug/SHA256SUMS
# The version is `version` in src/rust/Cargo.toml.
#
# Environment:
#   CONTAINER_ENGINE  docker or podman (default: first one found)
#   REBUILD_IMAGE=1   rebuild the builder image
# Needs network the first time (builder image, and the libc crate from crates.io);
# downloads are cached in .cache/rust/.
set -eu
cd "$(dirname "$0")"

LIST=src/rust/targets.txt
# "<triple> <name>" lines, comments and blanks removed
entries() { awk '!/^#/ && NF {print $1, $2}' "$LIST"; }

host_name() {
    case "$(uname -s)" in Linux) os=linux;; Darwin) os=darwin;; FreeBSD) os=freebsd;;
        *) echo "build.sh: unsupported host OS $(uname -s)" >&2; exit 1;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64;; aarch64|arm64) arch=arm64;;
        armv7*) arch=armv7;; armv6*) arch=armv6;; i?86) arch=386;; riscv64) arch=riscv64;;
        ppc64le) arch=ppc64le;; *) echo "build.sh: unsupported host arch $(uname -m)" >&2; exit 1;; esac
    echo "$os-$arch"
}

PROFILE=release
[ $# -gt 0 ] || set -- all
WANT=
for a in "$@"; do
    case "$a" in
        -l|--list) entries | awk '{printf "%-24s %s\n", $2, $1}'; echo "(groups: all linux static gnu macos|darwin freebsd host)"; exit 0;;
        -h|--help) sed -n '2,24p' "$0"; exit 0;;
        -g|--debug) PROFILE=release-debug;;
        all) WANT="$WANT $(entries | awk '{print $2}')";;
        linux) WANT="$WANT $(entries | awk '$2 ~ /^linux-/ {print $2}')";;
        static) WANT="$WANT $(entries | awk '$2 ~ /^linux-/ && $2 !~ /-gnu$/ {print $2}')";;
        gnu) WANT="$WANT $(entries | awk '$2 ~ /-gnu$/ {print $2}')";;
        darwin|macos) WANT="$WANT $(entries | awk '$2 ~ /^darwin-/ {print $2}')";;
        freebsd) WANT="$WANT $(entries | awk '$2 ~ /^freebsd-/ {print $2}')";;
        host) WANT="$WANT $(host_name)";;
        macos-*) WANT="$WANT darwin-${a#macos-}";;
        *) if entries | awk -v n="$a" '$2 == n {f=1} END {exit !f}'; then WANT="$WANT $a"
           else echo "build.sh: unknown target $a (see ./build.sh -l)" >&2; exit 1; fi;;
    esac
done
# only options (e.g. just --debug) means: all targets
[ -n "$(echo $WANT)" ] || WANT=$(entries | awk '{print $2}')
WANT=$(echo $WANT)   # normalise newlines to single spaces
# "<triple> <name>" for the wanted names, in list order, de-duplicated
SELECTED=$(entries | awk -v want=" $WANT " 'index(want, " " $2 " ") && !seen[$2]++')
[ -n "$SELECTED" ] || { echo "build.sh: nothing selected" >&2; exit 1; }

V=$(awk -F'"' '/^version *=/ {print $2; exit}' src/rust/Cargo.toml)
[ -n "$V" ] || { echo "build.sh: cannot read version from src/rust/Cargo.toml" >&2; exit 1; }
SHV=$(awk -F= '/^TMUXSB_VERSION=/ {sub(/[ #].*/, "", $2); print $2; exit}' src/sh/tmux-sidebar.sh)
[ "$SHV" = "$V" ] || { echo "build.sh: src/sh/tmux-sidebar.sh version ($SHV) != Cargo.toml ($V)" >&2; exit 1; }

if [ "$PROFILE" = release-debug ]; then KIND=debug; SUFFIX=-debug; else KIND=release; SUFFIX=; fi

ENGINE=${CONTAINER_ENGINE:-$(command -v docker || command -v podman || true)}
[ -n "$ENGINE" ] || { echo "build.sh: need docker or podman" >&2; exit 1; }
IMAGE=tmux-sidebar-rust-builder
if [ -n "${REBUILD_IMAGE:-}" ] || ! "$ENGINE" image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "building builder image $IMAGE (first run downloads zig and the Rust targets)..." >&2
    "$ENGINE" build -q -t "$IMAGE" -f src/rust/Dockerfile src/rust >/dev/null
fi

USER_ARGS=
case "$(basename "$ENGINE")" in docker) USER_ARGS="--user $(id -u):$(id -g)";; esac

mkdir -p "build/$KIND" "dist/$KIND" .cache/rust
# shellcheck disable=SC2086
exec "$ENGINE" run --rm $USER_ARGS \
    -v "$PWD":/src -w /src/src/rust \
    -e HOME=/tmp -e CARGO_HOME=/src/.cache/rust/cargo -e CARGO_TARGET_DIR=/src/.cache/rust/target \
    -e ZIG_GLOBAL_CACHE_DIR=/src/.cache/rust/zig -e ZIG_LOCAL_CACHE_DIR=/src/.cache/rust/zig-local \
    -e CARGO_ZIGBUILD_CACHE_DIR=/src/.cache/rust/zigbuild \
    -e SELECTED="$SELECTED" -e VERSION="$V" -e PROFILE="$PROFILE" -e KIND="$KIND" -e SUFFIX="$SUFFIX" \
    "$IMAGE" sh -c '
        cargo fmt --check || { echo "cargo fmt needed" >&2; exit 1; }
        bdir=/src/build/$KIND; ddir=/src/dist/$KIND; stage=/tmp/stage.$$
        echo "$SELECTED" | while read -r triple name; do
            if ! cargo zigbuild --profile "$PROFILE" --locked --target "$triple" 2>/tmp/err.$$; then
                echo "FAILED $name ($triple):" >&2; tail -5 /tmp/err.$$ >&2; echo FAIL >> /tmp/failed.$$; continue
            fi
            base=${triple%%.*}
            # copy to a temp name, then rename: works even if the old binary is running
            if ! cp "$CARGO_TARGET_DIR/$base/$PROFILE/tmux-sidebar" "$bdir/.tmp-$name" \
                 || ! mv -f "$bdir/.tmp-$name" "$bdir/tmux-sidebar-$name"; then
                echo "FAILED to copy $name into build/$KIND/" >&2; echo FAIL >> /tmp/failed.$$; continue
            fi
            echo "built build/$KIND/tmux-sidebar-$name ($VERSION)"
            # archive: tmux-sidebar-vX-<name>[-debug]/{tmux-sidebar,README.md}
            top=tmux-sidebar-v$VERSION-$name$SUFFIX
            rm -rf "$stage"; mkdir -p "$stage/$top"
            cp "$bdir/tmux-sidebar-$name" "$stage/$top/tmux-sidebar"
            cp /src/README.md "$stage/$top/"
            tar -C "$stage" --owner=0 --group=0 --numeric-owner -czf "$ddir/$top.tar.gz" "$top"
        done
        rm -rf "$stage"
        if [ -e /tmp/failed.$$ ]; then echo "$(wc -l < /tmp/failed.$$) target(s) failed" >&2; exit 1; fi
        files=$(cd "$ddir" && echo tmux-sidebar-v"$VERSION"-*.tar.gz)
        if [ "$KIND" = release ]; then
            cp /src/src/sh/tmux-sidebar.sh "$ddir/tmux-sidebar.sh" && chmod 755 "$ddir/tmux-sidebar.sh"
            files="$files tmux-sidebar.sh"
        fi
        (cd "$ddir" && sha256sum $files > SHA256SUMS)
        echo "done: binaries in build/$KIND/, archives in dist/$KIND/"'
