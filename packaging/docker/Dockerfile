##= COMPILER =##
FROM crystallang/crystal:1.22.3 AS crystal

##= BUILDER =##
# The same distro as the runner: a binary linked in the official image, on a
# newer Ubuntu, asks for a glibc and a libxml2 the runner does not have. The
# compiler itself is a static binary and runs anywhere.
FROM debian:13-slim AS builder
WORKDIR /hwaro

RUN apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates gcc git libc6-dev \
        libpcre2-dev libssl-dev libxml2-dev libyaml-dev pkg-config zlib1g-dev && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

COPY --from=crystal /usr/bin/crystal /usr/bin/shards /usr/bin/
COPY --from=crystal /usr/lib/crystal /usr/lib/crystal
COPY --from=crystal /usr/share/crystal /usr/share/crystal

COPY shard.yml shard.lock ./
# Keep downloaded repositories out of the dependency layer. The installed
# shards in lib/ must still be usable on a fresh builder with only layer cache.
RUN --mount=type=cache,id=hwaro-shards,target=/root/.cache/shards,sharing=locked \
    SHARDS_CACHE_PATH=/root/.cache/shards shards install --production

# An entrypoint-only change should never recompile the release binary.
COPY src/ src/
ARG TARGETARCH
# Parallelism comes from Crystal's execution contexts (see src/main.cr) so `hwaro build`
# can use multiple cores on big sites. Default workers = 4; override with
# CRYSTAL_WORKERS at run time.
RUN --mount=type=cache,id=hwaro-crystal-${TARGETARCH},target=/root/.cache/crystal,sharing=locked \
    shards build --release --no-debug --production && \
    strip /hwaro/bin/hwaro

##= RUNNER =##
FROM debian:13-slim

# Standard OCI labels
LABEL org.opencontainers.image.title="Hwaro"
LABEL org.opencontainers.image.description="Hwaro (화로) is a lightweight and fast static site generator written in Crystal."
LABEL org.opencontainers.image.authors="HAHWUL <hahwul@gmail.com>"
LABEL org.opencontainers.image.source="https://github.com/hahwul/hwaro"
LABEL org.opencontainers.image.documentation="https://github.com/hahwul/hwaro"
LABEL org.opencontainers.image.licenses="MIT"

# GitHub Action labels
LABEL "com.github.actions.name"="Hwaro Deploy to Pages"
LABEL "com.github.actions.description"="Build and deploy a Hwaro site to GitHub Pages"
LABEL "com.github.actions.icon"="octagon"
LABEL "com.github.actions.color"="white"

# Set default locale for the environment
ENV LC_ALL=C.UTF-8
ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US.UTF-8

RUN apt-get update && \
    apt-get install -y --no-install-recommends libxml2 zlib1g libyaml-0-2 git ca-certificates fonts-dejavu-core && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

COPY --from=builder /hwaro/bin/hwaro /usr/local/bin/hwaro
COPY --chmod=755 packaging/docker/entrypoint.sh /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
