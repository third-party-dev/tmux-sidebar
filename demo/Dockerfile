# Build context: the repository root.
#   docker build -f demo/Dockerfile -t tmux-sidebar-demo .
#   docker run --rm -t -v "$PWD/demo/out:/out" tmux-sidebar-demo
FROM golang:1.25-bookworm AS build
WORKDIR /src
COPY go.mod VERSION *.go ./
COPY conf ./conf
RUN CGO_ENABLED=0 go build -o /tmux-sidebar .

FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
        tmux asciinema procps less curl ca-certificates fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL -o /usr/local/bin/agg \
        https://github.com/asciinema/agg/releases/latest/download/agg-x86_64-unknown-linux-gnu \
    && chmod +x /usr/local/bin/agg
COPY --from=build /tmux-sidebar /usr/local/bin/tmux-sidebar
COPY demo/demo.sh demo/inner.tmux.conf /usr/local/bin/
ENV TERM=xterm-256color OUT=/out LANG=C.UTF-8
CMD ["demo.sh"]
