#!/bin/sh
# Build the Go implementation (src/golang) of tmux-sidebar inside a container (no Go toolchain needed on the host).
# Go cross-compiles everything from the one container; every binary lands in dist/.
#
#   ./build-golang.sh                  all targets below
#   ./build-golang.sh host             this machine only        -> dist/tmux-sidebar
#   ./build-golang.sh linux            every linux target
#   ./build-golang.sh macos freebsd    several groups (macos = darwin)
#   ./build-golang.sh linux/arm64 darwin/arm64     individual os/arch targets
#   ./build-golang.sh -l               list targets
#
# Outputs (all targets are static, CGO-free):
#   dist/tmux-sidebar-<os>-<arch>                           the binaries
#   dist/release/tmux-sidebar-v<VERSION>-<os>-<arch>.tar.gz  release archives
#   dist/release/SHA256SUMS                                  checksums of this version's archives
# dist/release/ holds exactly what gets attached to a GitHub release.
#
# Environment:
#   CONTAINER_ENGINE  docker or podman (default: first one found)
#   GO_IMAGE          builder image (default: docker.io/library/golang:1.25-bookworm)
set -eu
cd "$(dirname "$0")"

LINUX="linux/amd64 linux/arm64 linux/arm linux/386 linux/riscv64 linux/ppc64le linux/s390x linux/loong64 linux/mips64le"
DARWIN="darwin/amd64 darwin/arm64"
FREEBSD="freebsd/amd64 freebsd/arm64 freebsd/386 freebsd/arm freebsd/riscv64"
ALL="$LINUX $DARWIN $FREEBSD"

host_target() {
    case "$(uname -s)" in Linux) os=linux;; Darwin) os=darwin;; FreeBSD) os=freebsd;;
        *) echo "build-golang.sh: unsupported host OS $(uname -s)" >&2; exit 1;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64;; aarch64|arm64) arch=arm64;;
        armv7*|armv6*) arch=arm;; i?86) arch=386;; riscv64) arch=riscv64;;
        ppc64le) arch=ppc64le;; s390x) arch=s390x;;
        *) echo "build-golang.sh: unsupported host arch $(uname -m)" >&2; exit 1;; esac
    echo "$os/$arch"
}

[ $# -gt 0 ] || set -- all
TARGETS=
for a in "$@"; do
    case "$a" in
        -l|--list) for t in $ALL; do echo "$t"; done; echo "(groups: all linux macos|darwin freebsd host)"; exit 0;;
        -h|--help) sed -n '2,15p' "$0"; exit 0;;
        all) TARGETS="$TARGETS $ALL";;
        linux) TARGETS="$TARGETS $LINUX";;
        darwin|macos) TARGETS="$TARGETS $DARWIN";;
        freebsd) TARGETS="$TARGETS $FREEBSD";;
        host) TARGETS="$TARGETS host:$(host_target)";;
        macos/*) TARGETS="$TARGETS darwin/${a#macos/}";;
        */*) case " $ALL " in *" $a "*) TARGETS="$TARGETS $a";;
                *) echo "build-golang.sh: unknown target $a (see ./build-golang.sh -l)" >&2; exit 1;; esac;;
        *) echo "build-golang.sh: unknown target $a (see ./build-golang.sh -l)" >&2; exit 1;;
    esac
done

ENGINE=${CONTAINER_ENGINE:-$(command -v docker || command -v podman || true)}
[ -n "$ENGINE" ] || { echo "build-golang.sh: need docker or podman" >&2; exit 1; }
IMAGE=${GO_IMAGE:-docker.io/library/golang:1.25-bookworm}

# Docker runs as the invoking user so outputs are not root-owned;
# rootless podman already maps root to the invoking user.
USER_ARGS=
case "$(basename "$ENGINE")" in docker) USER_ARGS="--user $(id -u):$(id -g)";; esac

mkdir -p dist/release
# shellcheck disable=SC2086
exec "$ENGINE" run --rm $USER_ARGS \
    -v "$PWD":/src -w /src/src/golang \
    -e CGO_ENABLED=0 -e GOCACHE=/tmp/gocache -e GOPATH=/tmp/gopath -e HOME=/tmp \
    -e TARGETS="$TARGETS" \
    "$IMAGE" sh -c '
        test -z "$(gofmt -l .)" || { echo "gofmt needed:" >&2; gofmt -l . >&2; exit 1; }
        go vet ./... || exit 1
        v=$(cat VERSION); n=0; stage=/tmp/stage
        for t in $TARGETS; do
            plat=${t#host:}
            os=${plat%/*}; arch=${plat#*/}
            name=tmux-sidebar-$os-$arch
            case "$t" in host:*) name=tmux-sidebar;; esac
            GOOS=$os GOARCH=$arch go build -trimpath -ldflags "-s -w" -o "../../dist/$name" . \
                || { echo "FAILED $plat" >&2; exit 1; }
            echo "built dist/$name ($v)"; n=$((n+1))
            # release archive: tmux-sidebar-vX-os-arch/{tmux-sidebar,README.md,VERSION}
            top=tmux-sidebar-v$v-$os-$arch
            rm -rf "$stage"; mkdir -p "$stage/$top"
            cp "../../dist/$name" "$stage/$top/tmux-sidebar"
            cp ../../README.md VERSION "$stage/$top/"
            tar -C "$stage" --owner=0 --group=0 --numeric-owner -czf "../../dist/release/$top.tar.gz" "$top"
        done
        rm -rf "$stage"
        (cd ../../dist/release && sha256sum tmux-sidebar-v"$v"-*.tar.gz > SHA256SUMS)
        echo "$n target(s) built into dist/, archives in dist/release/"'
