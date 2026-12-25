#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: container-build.sh [options]

Options:
  --source DIR     Source directory (default: /workspace)
  --output DIR     Output directory for the final .deb package (default: /workspace)
  --version VER    Override package version (default: read from wails.json)
  --build-only     Compile binary only (no .deb)
  --package-only   Package .deb from an existing wails-build/bin/avda
  --help           Show this help

Runs inside the build container.
EOF
}

log() { printf '[container-build] %s\n' "$*"; }
err() { printf '[container-build] ERROR: %s\n' "$*" >&2; }

SOURCE_DIR="/workspace"
OUTPUT_DIR="/workspace"
VERSION_OVERRIDE=""
BUILD_ONLY=0
PACKAGE_ONLY=0

while [ $# -gt 0 ]; do
  case "$1" in
    --source) SOURCE_DIR="${2:-}"; shift 2 ;;
    --output) OUTPUT_DIR="${2:-}"; shift 2 ;;
    --version) VERSION_OVERRIDE="${2:-}"; shift 2 ;;
    --build-only) BUILD_ONLY=1; shift ;;
    --package-only) PACKAGE_ONLY=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) err "Unknown argument: $1"; usage >&2; exit 2 ;;
  esac
done

if [ "$BUILD_ONLY" -eq 1 ] && [ "$PACKAGE_ONLY" -eq 1 ]; then
  err "--build-only and --package-only are mutually exclusive"
  exit 2
fi

for cmd in go node npm wails dpkg-deb dpkg-shlibdeps file; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    err "Required command not found: $cmd"
    exit 1
  fi
done

if [ ! -d "$SOURCE_DIR" ]; then
  err "Source directory not found: $SOURCE_DIR"
  exit 1
fi
if [ ! -f "$SOURCE_DIR/wails.json" ] || [ ! -f "$SOURCE_DIR/go.mod" ]; then
  err "Source directory does not look like the AVDA repo (missing wails.json/go.mod): $SOURCE_DIR"
  exit 1
fi

mkdir -p "$OUTPUT_DIR"

# Resolve version
if [ -n "$VERSION_OVERRIDE" ]; then
  VERSION="$VERSION_OVERRIDE"
else
  VERSION="$(node -e "const fs=require('fs');const j=JSON.parse(fs.readFileSync(process.argv[1],'utf8'));process.stdout.write((j.info&&j.info.productVersion)||'')" "$SOURCE_DIR/wails.json")"
fi
if [ -z "$VERSION" ]; then
  err "Could not determine version (set info.productVersion in wails.json or pass --version)"
  exit 1
fi

ARCH="$(dpkg --print-architecture)"
PKG_NAME="avda"
BIN_NAME="avda"
# Normalize version for Debian (no leading 'v')
VERSION_DEB="${VERSION#v}"

log "Source: $SOURCE_DIR"
log "Output (.deb): $OUTPUT_DIR"
log "Version: $VERSION_DEB"
log "Architecture: $ARCH"

WORKDIR_BUILD="/tmp/avda-build"
rm -rf "$WORKDIR_BUILD"
mkdir -p "$WORKDIR_BUILD"

# Copy source to writable workspace (exclude host build outputs/caches)
log "Copying source to writable workspace..."
tar -C "$SOURCE_DIR" \
  --exclude='./.git' \
  --exclude='./wails-build/bin' \
  --exclude='./frontend/dist' \
  --exclude='./frontend/node_modules' \
  --exclude='./dist' \
  --exclude='./.tmp' \
  -cf - . | tar -C "$WORKDIR_BUILD" -xf -

cd "$WORKDIR_BUILD"

# Ensure git won't complain about ownership in mounted contexts
git config --global --add safe.directory "$WORKDIR_BUILD" >/dev/null 2>&1 || true
git config --global --add safe.directory "$SOURCE_DIR" >/dev/null 2>&1 || true

export HOME="${HOME:-/tmp/home}"
export GOCACHE="${GOCACHE:-/tmp/gocache}"
export GOMODCACHE="${GOMODCACHE:-/tmp/gomodcache}"
export npm_config_cache="${npm_config_cache:-/tmp/npmcache}"
mkdir -p "$HOME" "$GOCACHE" "$GOMODCACHE" "$npm_config_cache"

build_binary() {
  log "Installing frontend dependencies..."
  (cd frontend && npm ci --no-audit --no-fund)

  log "Building frontend..."
  (cd frontend && npm run build)

  log "Building Wails application (linux/$ARCH)..."
  # -clean clears wails-build/bin; -s skips frontend build (we built it above); -o sets output name
  wails build -clean -s -platform "linux/${ARCH}" -tags webkit2_41 -o "$BIN_NAME"

  local bin="wails-build/bin/$BIN_NAME"
  if [ ! -f "$bin" ]; then
    err "Expected binary not found: $bin"
    exit 1
  fi
  chmod 0755 "$bin"
  file "$bin" || true
  log "Binary built: $bin ($(du -h "$bin" | awk '{print $1}'))"
}

package_deb() {
  local bin="wails-build/bin/$BIN_NAME"
  if [ ! -f "$bin" ]; then
    err "Binary not found for packaging: $bin"
    err "Run a full build first (without --package-only) or ensure wails-build/bin/$BIN_NAME exists in source."
    exit 1
  fi

  local staging="/tmp/${PKG_NAME}_${VERSION_DEB}_${ARCH}"
  rm -rf "$staging"
  mkdir -p "$staging/DEBIAN" \
           "$staging/usr/bin" \
           "$staging/usr/share/applications" \
           "$staging/usr/share/icons/hicolor/scalable/apps" \
           "$staging/usr/share/doc/$PKG_NAME"

  install -m 0755 "$bin" "$staging/usr/bin/$BIN_NAME"

  # Desktop entry and icon (from packaging assets in source)
  if [ -f "$WORKDIR_BUILD/packaging/linux/avda.desktop" ]; then
    install -m 0644 "$WORKDIR_BUILD/packaging/linux/avda.desktop" "$staging/usr/share/applications/avda.desktop"
  else
    err "Missing packaging/linux/avda.desktop"
    exit 1
  fi
  if [ -f "$WORKDIR_BUILD/packaging/linux/avda.svg" ]; then
    install -m 0644 "$WORKDIR_BUILD/packaging/linux/avda.svg" "$staging/usr/share/icons/hicolor/scalable/apps/avda.svg"
  else
    err "Missing packaging/linux/avda.svg"
    exit 1
  fi

  # License/copyright notice
  if [ -f "$WORKDIR_BUILD/LICENSE" ]; then
    install -m 0644 "$WORKDIR_BUILD/LICENSE" "$staging/usr/share/doc/$PKG_NAME/copyright"
  fi

  # Compute installed size (KiB)
  local installed_size
  installed_size="$(du -ks "$staging" | awk '{print $1}')"

  # Compute runtime dependencies from the actual binary
  local depends
  depends=""
  local shlib_out
  shlib_out="$(mktemp /tmp/shlibdeps.XXXXXX)"
  # dpkg-shlibdeps expects a debian/control context; use a minimal one
  local shlib_dir="/tmp/shlibwork"
  rm -rf "$shlib_dir"
  mkdir -p "$shlib_dir/debian"
  cat > "$shlib_dir/debian/control" <<CTRL
Source: $PKG_NAME
Section: utils
Priority: optional
Maintainer: AVDA packagers <noreply@localhost>
Standards-Version: 4.6.2

Package: $PKG_NAME
Architecture: $ARCH
Description: placeholder
CTRL
  # Copy binary to where dpkg-shlibdeps can reference it
  mkdir -p "$shlib_dir/usr/bin"
  cp "$staging/usr/bin/$BIN_NAME" "$shlib_dir/usr/bin/$BIN_NAME"
  if (cd "$shlib_dir" && dpkg-shlibdeps -O "usr/bin/$BIN_NAME") >"$shlib_out" 2>/tmp/shlibdeps.err; then
    depends="$(sed -n 's/^shlibs:Depends=//p' "$shlib_out" | tr -d '\n')"
    log "Detected dependencies: $depends"
  else
    log "dpkg-shlibdeps could not determine deps automatically; using fallback"
    cat /tmp/shlibdeps.err >&2 || true
  fi
  rm -f "$shlib_out" /tmp/shlibdeps.err
  rm -rf "$shlib_dir"

  if [ -z "$depends" ]; then
    # Fallback for Ubuntu 24.04 Wails webkit2_41 build
    depends="libc6, libgtk-3-0t64, libwebkit2gtk-4.1-0"
    log "Using fallback dependencies: $depends"
  fi

  cat > "$staging/DEBIAN/control" <<CTRL
Package: $PKG_NAME
Version: $VERSION_DEB
Section: utils
Priority: optional
Architecture: $ARCH
Installed-Size: $installed_size
Depends: $depends
Maintainer: nlbol <nlbol@users.noreply.github.com>
Homepage: https://github.com/nlbol/avda
Description: Desktop app for Aegis Authenticator vaults
 Aegis Vault Desktop App (AVDA) is a desktop application for viewing
 one-time passwords generated from an Aegis Authenticator vault backup
 or export file. Built with Wails and Svelte.
CTRL

  # Sanity check control
  log "Control file:"
  sed 's/^/  /' "$staging/DEBIAN/control"

  local out_deb="${PKG_NAME}_${VERSION_DEB}_${ARCH}.deb"
  local tmp_deb="$OUTPUT_DIR/.${out_deb}.tmp"

  log "Building .deb package..."
  dpkg-deb --build --root-owner-group "$staging" "$tmp_deb"

  log "Validating .deb..."
  dpkg-deb --info "$tmp_deb" >/dev/null
  dpkg-deb --contents "$tmp_deb" >/dev/null

  # Ensure it contains the binary
  local deb_contents
  deb_contents="$(dpkg-deb --contents "$tmp_deb")"
  if ! printf '%s\n' "$deb_contents" | grep -Fq "./usr/bin/$BIN_NAME"; then
    err "Package does not contain /usr/bin/$BIN_NAME"
    rm -f "$tmp_deb"
    exit 1
  fi

  mv -f "$tmp_deb" "$OUTPUT_DIR/$out_deb"
  chmod 0644 "$OUTPUT_DIR/$out_deb" || true

  log "Package created: $OUTPUT_DIR/$out_deb"
  log "Package info:"
  dpkg-deb --info "$OUTPUT_DIR/$out_deb" | sed 's/^/  /'
  log "Package size: $(du -h "$OUTPUT_DIR/$out_deb" | awk '{print $1}')"
}

if [ "$PACKAGE_ONLY" -eq 1 ]; then
  # For package-only, prefer an existing built binary from source (wails-build/bin or project root)
  if [ -d "$SOURCE_DIR/wails-build/bin" ]; then
    mkdir -p "$WORKDIR_BUILD/wails-build/bin"
    cp -a "$SOURCE_DIR/wails-build/bin/." "$WORKDIR_BUILD/wails-build/bin/"
  fi
  if [ ! -f "$WORKDIR_BUILD/wails-build/bin/$BIN_NAME" ] && [ -f "$SOURCE_DIR/$BIN_NAME" ]; then
    mkdir -p "$WORKDIR_BUILD/wails-build/bin"
    cp -f "$SOURCE_DIR/$BIN_NAME" "$WORKDIR_BUILD/wails-build/bin/$BIN_NAME"
  fi
  if [ ! -f "$WORKDIR_BUILD/wails-build/bin/$BIN_NAME" ]; then
    err "--package-only requested but no built binary found at $SOURCE_DIR/wails-build/bin/$BIN_NAME or $SOURCE_DIR/$BIN_NAME"
    exit 1
  fi
  package_deb
else
  build_binary
  if [ "$BUILD_ONLY" -eq 0 ]; then
    package_deb
  else
    # Build-only: keep binary in temporary build workspace (do not export standalone binary)
    log "Build-only: compiled binary available at $WORKDIR_BUILD/wails-build/bin/$BIN_NAME (not exported)"
  fi
fi

log "Done."
