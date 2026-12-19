# Builder image for ../../build-rust.sh: Rust + zig (as the cross linker) +
# cargo-zigbuild + every target we ship, so one container builds them all.
FROM rust:1-bookworm
RUN apt-get update && apt-get install -y --no-install-recommends python3-pip \
    && rm -rf /var/lib/apt/lists/* \
    && pip install --no-cache-dir --break-system-packages ziglang cargo-zigbuild
RUN rustup component add rustfmt clippy
COPY targets.txt /tmp/targets.txt
RUN rustup target add $(awk '!/^#/ && NF {print $1}' /tmp/targets.txt | sed 's/\.[0-9.]*$//' | sort -u)
