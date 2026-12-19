#!/bin/sh
# Build tmux-sidebar inside a container, so no Go toolchain is needed on the host.
#   ./build.sh                 -> ./tmux-sidebar for this machine's architecture
#   GOARCH=arm64 ./build.sh    -> cross-build (output: ./tmux-sidebar-linux-arm64)
# Environment:
#   CONTAINER_ENGINE  docker or podman (default: first one found)
#   GO_IMAGE          builder image (default: docker.io/library/golang:1.25-bookworm)
#   GOARCH            target architecture (default: host's)
set -eu
cd "$(dirname "$0")"

ENGINE=${CONTAINER_ENGINE:-$(command -v docker || command -v podman || true)}
[ -n "$ENGINE" ] || { echo "build.sh: need docker or podman" >&2; exit 1; }
IMAGE=${GO_IMAGE:-docker.io/library/golang:1.25-bookworm}

if [ -n "${GOARCH:-}" ]; then OUT=tmux-sidebar-linux-$GOARCH; else OUT=tmux-sidebar; fi

# Docker runs as the invoking user so the output is not root-owned;
# rootless podman already maps root to the invoking user.
USER_ARGS=
case "$(basename "$ENGINE")" in docker) USER_ARGS="--user $(id -u):$(id -g)";; esac

# shellcheck disable=SC2086
exec "$ENGINE" run --rm $USER_ARGS \
    -v "$PWD":/src -w /src \
    -e CGO_ENABLED=0 -e GOOS=linux ${GOARCH:+-e GOARCH="$GOARCH"} \
    -e GOCACHE=/tmp/gocache -e GOPATH=/tmp/gopath -e HOME=/tmp \
    -e OUT="$OUT" \
    "$IMAGE" sh -c '
        test -z "$(gofmt -l .)" || { echo "gofmt needed:" >&2; gofmt -l . >&2; exit 1; }
        go vet ./... &&
        go build -trimpath -ldflags "-s -w" -o "$OUT" . &&
        echo "built $OUT ($(cat VERSION))"'
