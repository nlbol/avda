# syntax=docker/dockerfile:1
FROM ubuntu:24.04

ARG DEBIAN_FRONTEND=noninteractive
ARG GO_VERSION=1.26.0
ARG NODE_VERSION=22.14.0
ARG WAILS_VERSION=v2.17.1

LABEL org.opencontainers.image.title="avda-builder" \
      org.opencontainers.image.description="Build environment for AVDA (Aegis Vault Desktop App) on Ubuntu 24.04" \
      org.opencontainers.image.source="https://github.com/nlbol/avda" \
      org.opencontainers.image.licenses="GPL-3.0-only"

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      git \
      build-essential \
      pkg-config \
      libgtk-3-dev \
      libwebkit2gtk-4.1-dev \
      file \
      dpkg-dev \
      xz-utils \
      patchelf \
    && rm -rf /var/lib/apt/lists/*

# Install Go (arch-aware)
ARG TARGETARCH
RUN set -eu; \
    arch="${TARGETARCH:-}"; \
    if [ -z "$arch" ]; then \
      dpkgArch="$(dpkg --print-architecture)"; \
      case "$dpkgArch" in \
        amd64) arch=amd64 ;; \
        arm64) arch=arm64 ;; \
        *) echo "Unsupported architecture: $dpkgArch" >&2; exit 1 ;; \
      esac; \
    fi; \
    case "$arch" in \
      amd64|arm64) goArch="$arch" ;; \
      *) echo "Unsupported TARGETARCH: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-${goArch}.tar.gz" -o /tmp/go.tgz; \
    rm -rf /usr/local/go; \
    tar -C /usr/local -xzf /tmp/go.tgz; \
    rm -f /tmp/go.tgz; \
    /usr/local/go/bin/go version

# Install Node.js (arch-aware)
RUN set -eu; \
    arch="${TARGETARCH:-}"; \
    if [ -z "$arch" ]; then \
      dpkgArch="$(dpkg --print-architecture)"; \
      case "$dpkgArch" in \
        amd64) arch=amd64 ;; \
        arm64) arch=arm64 ;; \
        *) echo "Unsupported architecture: $dpkgArch" >&2; exit 1 ;; \
      esac; \
    fi; \
    case "$arch" in \
      amd64) nodeArch=x64 ;; \
      arm64) nodeArch=arm64 ;; \
      *) echo "Unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${nodeArch}.tar.xz" -o /tmp/node.tar.xz; \
    tar -C /usr/local --strip-components=1 -xJf /tmp/node.tar.xz; \
    rm -f /tmp/node.tar.xz; \
    node --version; npm --version

ENV PATH="/usr/local/go/bin:/go/bin:${PATH}" \
    GOPATH="/go" \
    GOCACHE="/tmp/gocache" \
    GOMODCACHE="/tmp/gomodcache" \
    npm_config_cache="/tmp/npmcache"

# Install Wails CLI (pinned)
RUN go install "github.com/wailsapp/wails/v2/cmd/wails@${WAILS_VERSION}" \
    && /go/bin/wails version

# Non-root build user (default). Runtime may override UID/GID via --user/--userns=keep-id.
RUN useradd -m -u 10001 -s /bin/bash builder \
    && mkdir -p /workspace /out /tmp/gocache /tmp/gomodcache /tmp/npmcache /tmp/home \
    && chown -R builder:builder /workspace /out /go /tmp/gocache /tmp/gomodcache /tmp/npmcache /tmp/home \
    && chmod -R a+rwx /tmp/gocache /tmp/gomodcache /tmp/npmcache /tmp/home \
    && chmod -R a+rx /go

ENV HOME=/tmp/home

WORKDIR /workspace
USER builder

ENTRYPOINT ["/bin/bash"]
