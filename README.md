# avda

Aegis Vault Desktop App is a desktop application for viewing one-time passwords generated from an [Aegis Authenticator](https://github.com/beemdevelopment/Aegis) vault backup or export file. 

The app is built with [Wails](https://github.com/wailsapp/wails) and [Svelte](https://github.com/sveltejs/svelte) and uses the [avdu](https://github.com/Sammy-T/avdu) module for OTP handling.

> [!NOTE]
> I built this app as a helper utility that can be used for convenient OTP access while on your personal desktop. While it does feature some of the basic functionality of Aegis Authenticator, it isn't intended to be a standalone 2FA app.

> [!NOTE]
> HOTP is not implemented due to syncing concerns.

![avda_screen_04](https://github.com/user-attachments/assets/7b997ab6-3cfc-4b28-90a2-5e0e4d262ca5)
![avda_screen_05](https://github.com/user-attachments/assets/b41efff8-f6ca-4aba-be3d-17de060a46bb)


## Getting started

Just run the binary matching your OS and open your local vault file.

> [!NOTE]
> The application is not code signed so a warning may pop up when running it.

## Development

Requirements:

- Node.js
- Go
- Wails

Check <https://wails.io/docs/gettingstarted/installation> for OS specific requirements.

### Run the dev environment

```bash
wails dev
```

### Build the app

```bash
wails build
```

This will build the app binary to the `wails-build/bin` directory (configured via `build:dir` in `wails.json`).

## Containerized build and Debian packaging (Ubuntu 24.04)

This repository includes a reproducible containerized build flow for Linux. It compiles AVDA from source inside an Ubuntu 24.04 container and produces **only** the Debian package in the project root:

```text
./avda_<version>_<arch>.deb
```

The compiled binary stays inside the container work directory and is included only inside the `.deb` (`/usr/bin/avda`). No standalone binary is exported to the project root or `dist/`, and `dist/` is not used.

### Host requirements

- Linux host (tested on x86_64)
- **Podman** (preferred) or **Docker** configured for rootless use
- Internet access during the build (apt packages, Go toolchain, Node.js, Go modules, npm packages)
- No Go/Node/Wails installation required on the host

### Podman vs Docker

- **Podman (default):** preferred. Rootless mode works with `--userns=keep-id`; no daemon required.
- **Docker:** supported as an alternative. The script uses `--user $(id -u):$(id -g)` so generated files are owned by the host user.

The script auto-detects the engine and uses Podman when available. You can force a specific engine with `--engine`.

### Install Podman (Ubuntu)

```bash
sudo apt-get update
sudo apt-get install -y podman
```

### Install Docker

Follow the official Docker Engine installation for your distro: <https://docs.docker.com/engine/install/>

For rootless Docker (recommended), also configure: <https://docs.docker.com/engine/security/rootless/>

### Build

The main entry point is:

```bash
./build
```

What it does:

1. Detects Podman/Docker (Podman preferred).
2. Builds (or reuses) the `avda-builder:ubuntu24.04` image.
3. Mounts the repository read-only inside the container (and read-write only for writing the final `.deb` to the project root).
4. Compiles AVDA (Wails/Go/Svelte) inside the container into a temporary work directory.
5. Generates and validates the Debian package.
6. Writes the `.deb` directly to the project root on the host.

### Output artifacts

| Artifact | Location |
|---|---|
| Debian package | `./avda_<version>_<arch>.deb` (project root) |

No standalone `avda` binary and no `dist/` directory are generated.

### Options

```bash
# Compilación completa con detección automática
./build

# Forzar Podman
./build --engine podman

# Forzar Docker
./build --engine docker

# Reconstruir la imagen
./build --rebuild

# Limpiar resultados temporales de compilación
./build --clean

# Entrar en el contenedor
./build --shell

# Mostrar ayuda
./build --help
```

Additional options:

- `--build-only`: compile inside the container (no `.deb`, no standalone binary exported).
- `--package-only`: package a `.deb` from an existing `wails-build/bin/avda` (no compile).
- `CONTAINER_ENGINE`: environment variable equivalent to `--engine`.

### Debian package details

The `.deb` is built from the compiled binary and project packaging assets (`packaging/linux/`). The script:

- sets package metadata (name, version from `wails.json`, architecture, installed size),
- computes runtime dependencies with `dpkg-shlibdeps` (with a safe fallback),
- installs the binary to `/usr/bin/avda`,
- installs desktop entry and icon,
- validates the package with `dpkg-deb --info` and `dpkg-deb --contents`.

Install it with:

```bash
sudo apt install ./avda_<version>_<arch>.deb
```

### Cleaning

Remove temporary build artifacts only:

```bash
./build --clean
```

This removes only generated temporary artifacts (`.avda_*.deb.tmp`, `./avda` if left by a previous version, `wails-build/bin/`). It **does not** remove the final `.deb`, source files, configuration, packaging assets, scripts, or documentation.

Remove the builder image (optional):

```bash
podman rmi avda-builder:ubuntu24.04
# or
docker rmi avda-builder:ubuntu24.04
```

### Troubleshooting

- **No usable container engine found**: install Podman/Docker and make sure it works rootless (`podman info` / `docker info`).
- **Permission denied writing `.deb` in repo root**: ensure the project root is owned by your user (the script does not use `sudo`).
- **Network errors during build**: the containerized build downloads dependencies (apt/go/node/npm/modules). Check connectivity/proxy settings.
- **SELinux issues (Podman)**: the script adds `:Z` to the output mount when SELinux is enforcing; if your environment has custom SELinux policies, adjust mount options.
- **Different Go/Node/Wails versions**: Dockerfile build args (`GO_VERSION`, `NODE_VERSION`, `WAILS_VERSION`) can be overridden when building the image manually.

### GitHub Actions / Releases

The Linux release build uses the same containerized script (`./build --engine docker`) on `ubuntu-24.04` to produce the `.deb` in the project root and a Linux zip extracted from it. macOS and Windows builds remain native runner builds (using `wails-build` as Wails build directory) and publish their zip artifacts in the same release workflow.
