#!/bin/sh
# Build the Rust implementation (src/rust) of tmux-sidebar for many targets from
# ONE container (rust + zig + cargo-zigbuild; see src/rust/Dockerfile).
# Binaries land in dist/rust/tmux-sidebar-<name>.
#
#   ./build-rust.sh                  every target in src/rust/targets.txt
#   ./build-rust.sh host             this machine's static (musl) or native target only
#   ./build-rust.sh linux            a group: linux, static, gnu, macos|darwin, freebsd
#   ./build-rust.sh linux-arm64 darwin-arm64   individual targets, by output name
#   ./build-rust.sh -l               list targets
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
        *) echo "build-rust.sh: unsupported host OS $(uname -s)" >&2; exit 1;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64;; aarch64|arm64) arch=arm64;;
        armv7*) arch=armv7;; armv6*) arch=armv6;; i?86) arch=386;; riscv64) arch=riscv64;;
        ppc64le) arch=ppc64le;; *) echo "build-rust.sh: unsupported host arch $(uname -m)" >&2; exit 1;; esac
    echo "$os-$arch"
}

[ $# -gt 0 ] || set -- all
WANT=
for a in "$@"; do
    case "$a" in
        -l|--list) entries | awk '{printf "%-24s %s\n", $2, $1}'; echo "(groups: all linux static gnu macos|darwin freebsd host)"; exit 0;;
        -h|--help) sed -n '2,14p' "$0"; exit 0;;
        all) WANT="$WANT $(entries | awk '{print $2}')";;
        linux) WANT="$WANT $(entries | awk '$2 ~ /^linux-/ {print $2}')";;
        static) WANT="$WANT $(entries | awk '$2 ~ /^linux-/ && $2 !~ /-gnu$/ {print $2}')";;
        gnu) WANT="$WANT $(entries | awk '$2 ~ /-gnu$/ {print $2}')";;
        darwin|macos) WANT="$WANT $(entries | awk '$2 ~ /^darwin-/ {print $2}')";;
        freebsd) WANT="$WANT $(entries | awk '$2 ~ /^freebsd-/ {print $2}')";;
        host) WANT="$WANT $(host_name)";;
        macos-*) WANT="$WANT darwin-${a#macos-}";;
        *) if entries | awk -v n="$a" '$2 == n {f=1} END {exit !f}'; then WANT="$WANT $a"
           else echo "build-rust.sh: unknown target $a (see ./build-rust.sh -l)" >&2; exit 1; fi;;
    esac
done
WANT=$(echo $WANT)   # normalise newlines to single spaces
# "<triple> <name>" for the wanted names, in list order, de-duplicated
SELECTED=$(entries | awk -v want=" $WANT " 'index(want, " " $2 " ") && !seen[$2]++')
[ -n "$SELECTED" ] || { echo "build-rust.sh: nothing selected" >&2; exit 1; }

# The crate version must match the shared VERSION file.
V=$(tr -d '[:space:]' < src/golang/VERSION)
CV=$(awk -F'"' '/^version *=/ {print $2; exit}' src/rust/Cargo.toml)
[ "$V" = "$CV" ] || { echo "build-rust.sh: src/rust/Cargo.toml version ($CV) != src/golang/VERSION ($V)" >&2; exit 1; }

ENGINE=${CONTAINER_ENGINE:-$(command -v docker || command -v podman || true)}
[ -n "$ENGINE" ] || { echo "build-rust.sh: need docker or podman" >&2; exit 1; }
IMAGE=tmux-sidebar-rust-builder
if [ -n "${REBUILD_IMAGE:-}" ] || ! "$ENGINE" image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "building builder image $IMAGE (first run downloads zig and the Rust targets)..." >&2
    "$ENGINE" build -q -t "$IMAGE" -f src/rust/Dockerfile src/rust >/dev/null
fi

USER_ARGS=
case "$(basename "$ENGINE")" in docker) USER_ARGS="--user $(id -u):$(id -g)";; esac

mkdir -p dist/rust .cache/rust
# shellcheck disable=SC2086
exec "$ENGINE" run --rm $USER_ARGS \
    -v "$PWD":/src -w /src/src/rust \
    -e HOME=/tmp -e CARGO_HOME=/src/.cache/rust/cargo -e CARGO_TARGET_DIR=/src/.cache/rust/target \
    -e ZIG_GLOBAL_CACHE_DIR=/src/.cache/rust/zig -e ZIG_LOCAL_CACHE_DIR=/src/.cache/rust/zig-local \
    -e CARGO_ZIGBUILD_CACHE_DIR=/src/.cache/rust/zigbuild \
    -e SELECTED="$SELECTED" -e VERSION="$V" \
    "$IMAGE" sh -c '
        cargo fmt --check || { echo "cargo fmt needed" >&2; exit 1; }
        n=0; fail=0
        echo "$SELECTED" | while read -r triple name; do
            if cargo zigbuild --release --locked --target "$triple" 2>/tmp/err.$$; then
                base=${triple%%.*}
                # copy to a temp name, then rename: works even if the old binary is running
                if cp "$CARGO_TARGET_DIR/$base/release/tmux-sidebar" "/src/dist/rust/.tmp-$name" && mv -f "/src/dist/rust/.tmp-$name" "/src/dist/rust/tmux-sidebar-$name"; then
                    echo "built dist/rust/tmux-sidebar-$name ($VERSION)"
                else
                    echo "FAILED to copy $name into dist/rust/" >&2; echo FAIL >> /tmp/failed.$$
                fi
            else
                echo "FAILED $name ($triple):" >&2; tail -5 /tmp/err.$$ >&2; echo FAIL >> /tmp/failed.$$
            fi
        done
        if [ -e /tmp/failed.$$ ]; then echo "$(wc -l < /tmp/failed.$$) target(s) failed" >&2; exit 1; fi
        echo "done: binaries in dist/rust/"'
