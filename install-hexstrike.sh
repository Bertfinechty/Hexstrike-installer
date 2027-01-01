#!/usr/bin/env bash
#
# install-hexstrike.sh — one-click Docker installer for HexStrike AI.
#
# Companion to pentagi-installer. Targets macOS and Debian/Kali.
#
# The official 0x4m4/hexstrike-ai repo ships NO Dockerfile — it's a plain
# Python app. This installer therefore generates its own Dockerfile +
# docker-compose.yml from the real source and builds locally. No third-party
# image is pulled (so no Docker Hub rate-limit 429), and nothing runs from an
# image you can't inspect.
#
# SECURITY NOTE — READ THIS:
#   The HexStrike server has critical, publicly reported, unfixed issues:
#     * CVE-2025-35028 (CVSS 9.1) — command injection -> RCE as root.
#     * CVE-2026-90619 / 90620    — command injection + missing auth.
#   Anyone who can reach the port effectively gets root on the host, so this
#   installer maps the container to 127.0.0.1 ONLY — never your LAN. The
#   server binds 0.0.0.0 *inside* the container; the host only exposes
#   localhost. Run it ONLY inside a throwaway VM you control.
#
# Authorized testing only. Stay in scope.
#
set -euo pipefail

# ---------------------------------------------------------------------------
# Config (override via env, e.g. HEXSTRIKE_PORT=9999 ./install-hexstrike.sh)
# ---------------------------------------------------------------------------
REPO_URL="${HEXSTRIKE_REPO:-https://github.com/0x4m4/hexstrike-ai.git}"
INSTALL_DIR="${HEXSTRIKE_DIR:-$HOME/hexstrike-ai}"
BIND_ADDR="127.0.0.1"                         # hard-coded localhost on the host
HEXSTRIKE_PORT="${HEXSTRIKE_PORT:-8888}"
CONTAINER_NAME="${HEXSTRIKE_CONTAINER:-hexstrike}"
# TOOLSET=minimal -> python:slim base + a small common toolset (small, fast).
# TOOLSET=kali    -> kalilinux/kali-rolling + kali-tools-top10 (big, but the
#                    150+ tools HexStrike expects). Large download.
TOOLSET="${HEXSTRIKE_TOOLSET:-minimal}"

# ---------------------------------------------------------------------------
# Pretty output
# ---------------------------------------------------------------------------
c_reset=$'\033[0m'; c_grn=$'\033[32m'; c_ylw=$'\033[33m'; c_red=$'\033[31m'; c_cyn=$'\033[36m'
info()  { printf '%s[*]%s %s\n' "$c_cyn" "$c_reset" "$*"; }
ok()    { printf '%s[+]%s %s\n' "$c_grn" "$c_reset" "$*"; }
warn()  { printf '%s[!]%s %s\n' "$c_ylw" "$c_reset" "$*"; }
err()   { printf '%s[x]%s %s\n' "$c_red" "$c_reset" "$*" >&2; }
die()   { err "$*"; exit 1; }

# ---------------------------------------------------------------------------
# Platform detection
# ---------------------------------------------------------------------------
detect_os() {
  case "$(uname -s)" in
    Darwin) OS="macos" ;;
    Linux)
      if [ -r /etc/os-release ]; then
        . /etc/os-release
        case "${ID:-}${ID_LIKE:-}" in
          *debian*|*kali*|*ubuntu*) OS="debian" ;;
          *) OS="linux" ;;
        esac
      else OS="linux"; fi ;;
    *) die "Unsupported OS: $(uname -s). Covers macOS and Debian/Kali." ;;
  esac
  info "Detected platform: $OS"
}

have() { command -v "$1" >/dev/null 2>&1; }

check_git() {
  have git || die "git is required (macOS: xcode-select --install ; Debian/Kali: sudo apt install -y git)."
  ok "git is available."
}

check_docker() {
  if ! have docker; then
    err "Docker is not installed."
    case "$OS" in
      macos)  warn "Install Docker Desktop: https://www.docker.com/products/docker-desktop/ (or: brew install --cask docker)" ;;
      debian) warn "Install: sudo apt update && sudo apt install -y docker.io docker-compose-plugin (then add yourself to the docker group and re-login)" ;;
      *)      warn "Install Docker Engine: https://docs.docker.com/engine/install/" ;;
    esac
    die "Re-run once Docker is available."
  fi
  docker info >/dev/null 2>&1 || die "Docker is installed but the daemon isn't reachable. Start it and re-run."
  # Prefer the compose plugin; fall back to legacy docker-compose.
  if docker compose version >/dev/null 2>&1; then COMPOSE="docker compose"
  elif have docker-compose;            then COMPOSE="docker-compose"
  else die "Docker Compose not found. Install the compose plugin (Debian/Kali: sudo apt install -y docker-compose-plugin)."; fi
  ok "Docker and Compose are ready ($COMPOSE)."
}

# ---------------------------------------------------------------------------
# Clone / update
# ---------------------------------------------------------------------------
fetch_repo() {
  if [ -d "$INSTALL_DIR/.git" ]; then
    info "Updating existing checkout in $INSTALL_DIR ..."
    git -C "$INSTALL_DIR" pull --ff-only || warn "Could not fast-forward; using existing checkout."
  else
    info "Cloning $REPO_URL -> $INSTALL_DIR ..."
    git clone --depth 1 "$REPO_URL" "$INSTALL_DIR"
  fi
  [ -f "$INSTALL_DIR/hexstrike_server.py" ] || die "hexstrike_server.py not found — unexpected repo layout."
  ok "Source is in $INSTALL_DIR"
}

# ---------------------------------------------------------------------------
# Generate our own Dockerfile + compose (the repo has none)
# ---------------------------------------------------------------------------
write_build_files() {
  local base core_apt opt_apt
  if [ "$TOOLSET" = "kali" ]; then
    base="kalilinux/kali-rolling"
    # Must-have build/runtime deps on the Kali base.
    core_apt="build-essential python3-dev python3-pip python3-venv libffi-dev libssl-dev pkg-config git curl ca-certificates"
    # Best-effort: the big metapackage of common tools.
    opt_apt="kali-tools-top10"
    warn "TOOLSET=kali: large base image and toolset download ahead."
  else
    base="python:3.12-slim"
    # Must-have build/runtime deps — these exist in Debian main.
    core_apt="build-essential python3-dev libffi-dev libssl-dev pkg-config git curl ca-certificates dnsutils nmap"
    # Best-effort extras — some may be absent on a given arch/release; skipped if so.
    opt_apt="whatweb hydra john"
    info "TOOLSET=minimal: slim base + a few common tools. (Most of the 150+ tools are NOT here — use HEXSTRIKE_TOOLSET=kali for real work.)"
  fi

  info "Writing Dockerfile and docker-compose.yml into the clone ..."
  cat > "$INSTALL_DIR/Dockerfile.hexstrike" <<EOF
# Generated by install-hexstrike.sh — builds HexStrike from source.
FROM ${base}

ENV DEBIAN_FRONTEND=noninteractive \\
    PIP_NO_CACHE_DIR=1 \\
    HEXSTRIKE_HOST=0.0.0.0 \\
    HEXSTRIKE_PORT=8888

# Core build/runtime deps MUST succeed; the extra security tools are installed
# best-effort (a package missing on this arch/release is skipped, not fatal).
RUN apt-get update \\
 && apt-get install -y --no-install-recommends ${core_apt} \\
 && for pkg in ${opt_apt}; do \\
      apt-get install -y --no-install-recommends "\$pkg" \\
        || echo "[!] optional package '\$pkg' not available here — skipping"; \\
    done \\
 && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/hexstrike
COPY . /opt/hexstrike

# Core deps the server imports at startup — MUST succeed.
RUN python3 -m pip install --break-system-packages --no-cache-dir \\
    "flask>=2.3,<4" "requests>=2.31,<3" "psutil>=5.9,<6" "fastmcp>=0.2,<1" \\
    "beautifulsoup4>=4.12,<5" "selenium>=4.15,<5" "webdriver-manager>=4,<5" \\
    "aiohttp>=3.8,<4" "mitmproxy>=9,<11"

# Heavy binary-analysis deps — best-effort so the build never breaks on them.
RUN python3 -m pip install --break-system-packages --no-cache-dir \\
    "pwntools>=4.10,<5" "angr>=9.2,<10" "bcrypt==4.0.1" \\
 || echo "[!] Skipped heavy binary-analysis deps (angr/pwntools) — server still runs."

EXPOSE 8888
CMD ["python3", "hexstrike_server.py"]
EOF

  cat > "$INSTALL_DIR/docker-compose.hexstrike.yml" <<EOF
# Generated by install-hexstrike.sh
services:
  hexstrike:
    build:
      context: .
      dockerfile: Dockerfile.hexstrike
    image: hexstrike-ai:local
    container_name: ${CONTAINER_NAME}
    restart: unless-stopped
    environment:
      HEXSTRIKE_HOST: "0.0.0.0"     # bind inside the container only
      HEXSTRIKE_PORT: "8888"
    ports:
      - "${BIND_ADDR}:${HEXSTRIKE_PORT}:8888"   # host side: localhost ONLY
EOF
  ok "Build files written (Dockerfile.hexstrike, docker-compose.hexstrike.yml)."
}

# ---------------------------------------------------------------------------
# Build + run
# ---------------------------------------------------------------------------
build_and_run() {
  cd "$INSTALL_DIR"
  info "Building the image from source (first run can take several minutes)..."
  $COMPOSE -f docker-compose.hexstrike.yml build
  info "Starting HexStrike on ${BIND_ADDR}:${HEXSTRIKE_PORT} (localhost only)..."
  $COMPOSE -f docker-compose.hexstrike.yml up -d
  sleep 2
  if docker ps --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
    ok "HexStrike is running."
  else
    err "Container is not running. Recent logs:"
    $COMPOSE -f docker-compose.hexstrike.yml logs --tail 40 || true
    die "Startup failed — see logs above."
  fi
}

print_mcp_config() {
  cat <<EOF

${c_cyn}MCP client config${c_reset} — point your AI client at the local server via the
repo's bridge script:

  {
    "mcpServers": {
      "hexstrike": {
        "command": "python3",
        "args": ["$INSTALL_DIR/hexstrike_mcp.py", "--server", "http://${BIND_ADDR}:${HEXSTRIKE_PORT}"]
      }
    }
  }

Install the bridge's deps on the client side:
  cd "$INSTALL_DIR" && python3 -m venv .venv && . .venv/bin/activate && pip install -r requirements.txt
EOF
}

main() {
  printf '%s\n' "==============================================================="
  printf '%s\n' "  HexStrike AI installer (Docker, built from source, localhost)"
  printf '%s\n' "==============================================================="
  warn "HexStrike's server has critical unpatched CVEs (RCE as root, missing auth)."
  warn "This installer keeps it on 127.0.0.1. Run it ONLY on a VM you control."
  printf '\n'

  detect_os
  check_git
  check_docker
  fetch_repo
  write_build_files
  build_and_run

  printf '\n'; ok "Done."
  local C="$COMPOSE -f docker-compose.hexstrike.yml"
  info "Server:  http://${BIND_ADDR}:${HEXSTRIKE_PORT}"
  info "Logs:    (cd $INSTALL_DIR && $C logs -f)"
  info "Stop:    (cd $INSTALL_DIR && $C down)"
  info "Start:   (cd $INSTALL_DIR && $C up -d)"
  info "Rebuild: (cd $INSTALL_DIR && $C build --no-cache)"
  print_mcp_config
  printf '\n'
  warn "Do not expose port ${HEXSTRIKE_PORT} beyond localhost. For remote use:"
  warn "  ssh -L ${HEXSTRIKE_PORT}:127.0.0.1:${HEXSTRIKE_PORT} you@your-vm"
}

main "$@"
