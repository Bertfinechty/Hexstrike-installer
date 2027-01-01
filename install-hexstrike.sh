#!/usr/bin/env bash
#
# install-hexstrike.sh — one-click installer for HexStrike AI (Docker-based)
#
# Companion to pentagi-installer. Targets macOS and Debian/Kali.
# Clones 0x4m4/hexstrike-ai and runs the MCP server in Docker, bound to
# localhost ONLY.
#
# SECURITY NOTE — READ THIS:
#   The HexStrike server has had critical, publicly reported vulnerabilities:
#     * CVE-2025-35028  (CVSS 9.1) — command injection -> remote code
#                        execution as root on the server host.
#     * CVE-2026-90619 / 90620 — command injection + missing authentication
#                        on the command endpoint.
#   There is no confirmed upstream fix as of this writing. Therefore this
#   installer:
#     - binds the container to 127.0.0.1 only (never 0.0.0.0 / your LAN),
#     - refuses to bind to a public interface,
#     - reminds you to run it only on a throwaway VM you control.
#   Do NOT expose port 8888 to your network or the internet.
#
# Authorized use only. You are responsible for staying in scope.
#
set -euo pipefail

# ---------------------------------------------------------------------------
# Config (override with env vars, e.g. HEXSTRIKE_PORT=9999 ./install-hexstrike.sh)
# ---------------------------------------------------------------------------
REPO_URL="${HEXSTRIKE_REPO:-https://github.com/0x4m4/hexstrike-ai.git}"
INSTALL_DIR="${HEXSTRIKE_DIR:-$HOME/hexstrike-ai}"
BIND_ADDR="127.0.0.1"                 # hard-coded localhost for safety
HEXSTRIKE_PORT="${HEXSTRIKE_PORT:-8888}"
CONTAINER_NAME="${HEXSTRIKE_CONTAINER:-hexstrike}"
IMAGE_NAME="hexstrike-ai:local"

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
      else
        OS="linux"
      fi
      ;;
    *) die "Unsupported OS: $(uname -s). This installer covers macOS and Debian/Kali." ;;
  esac
  info "Detected platform: $OS"
}

# ---------------------------------------------------------------------------
# Dependency checks
# ---------------------------------------------------------------------------
have() { command -v "$1" >/dev/null 2>&1; }

check_docker() {
  if ! have docker; then
    err "Docker is not installed."
    case "$OS" in
      macos)  warn "Install Docker Desktop: https://www.docker.com/products/docker-desktop/  (or: brew install --cask docker)" ;;
      debian) warn "Install with: sudo apt update && sudo apt install -y docker.io  (then: sudo usermod -aG docker \$USER and re-login)" ;;
      *)      warn "Install Docker Engine: https://docs.docker.com/engine/install/" ;;
    esac
    die "Re-run this script once Docker is available."
  fi
  if ! docker info >/dev/null 2>&1; then
    case "$OS" in
      macos) die "Docker is installed but not running. Start Docker Desktop and re-run." ;;
      *)     die "Cannot talk to the Docker daemon. Start it (sudo systemctl start docker) or add your user to the 'docker' group, then re-run." ;;
    esac
  fi
  ok "Docker is installed and running."
}

check_git() {
  have git || die "git is required. Install it (macOS: xcode-select --install ; Debian/Kali: sudo apt install -y git) and re-run."
  ok "git is available."
}

# ---------------------------------------------------------------------------
# Clone / update the repo
# ---------------------------------------------------------------------------
fetch_repo() {
  if [ -d "$INSTALL_DIR/.git" ]; then
    info "Updating existing checkout in $INSTALL_DIR ..."
    git -C "$INSTALL_DIR" pull --ff-only || warn "Could not fast-forward; leaving existing checkout as-is."
  else
    info "Cloning $REPO_URL -> $INSTALL_DIR ..."
    git clone --depth 1 "$REPO_URL" "$INSTALL_DIR"
  fi
  ok "Source is in $INSTALL_DIR"
}

# ---------------------------------------------------------------------------
# Build the image
# ---------------------------------------------------------------------------
build_image() {
  if [ -f "$INSTALL_DIR/Dockerfile" ]; then
    info "Building Docker image from the repo's Dockerfile (this pulls in the bundled security tools; it can take a while)..."
    docker build -t "$IMAGE_NAME" "$INSTALL_DIR"
    ok "Built image: $IMAGE_NAME"
  else
    warn "No Dockerfile found in the repo."
    warn "Falling back to the published image dennisleetw/hexstrike-ai:latest (third-party; verify you trust it)."
    IMAGE_NAME="dennisleetw/hexstrike-ai:latest"
    docker pull "$IMAGE_NAME"
  fi
}

# ---------------------------------------------------------------------------
# Run the container, localhost-bound
# ---------------------------------------------------------------------------
run_container() {
  # Remove any previous container with the same name.
  if docker ps -a --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
    info "Removing previous container '$CONTAINER_NAME' ..."
    docker rm -f "$CONTAINER_NAME" >/dev/null
  fi

  info "Starting HexStrike, bound to ${BIND_ADDR}:${HEXSTRIKE_PORT} (localhost only)..."
  docker run -d \
    --name "$CONTAINER_NAME" \
    --restart unless-stopped \
    -p "${BIND_ADDR}:${HEXSTRIKE_PORT}:8888" \
    "$IMAGE_NAME"

  sleep 2
  if docker ps --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
    ok "HexStrike is running."
  else
    err "Container exited. Recent logs:"
    docker logs --tail 40 "$CONTAINER_NAME" || true
    die "Startup failed — see logs above."
  fi
}

# ---------------------------------------------------------------------------
# MCP client config snippet
# ---------------------------------------------------------------------------
print_mcp_config() {
  cat <<EOF

${c_cyn}MCP client config${c_reset} — point your AI client (Claude Desktop, Cursor, VS Code, etc.)
at the local server. The MCP bridge script lives in the repo:

  {
    "mcpServers": {
      "hexstrike": {
        "command": "python3",
        "args": [
          "$INSTALL_DIR/hexstrike_mcp.py",
          "--server",
          "http://${BIND_ADDR}:${HEXSTRIKE_PORT}"
        ]
      }
    }
  }

(The bridge needs Python 3 and the repo's requirements on the client side:
   cd "$INSTALL_DIR" && python3 -m venv .venv && . .venv/bin/activate && pip install -r requirements.txt )
EOF
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
  printf '%s\n' "==============================================================="
  printf '%s\n' "  HexStrike AI installer (Docker, localhost-bound)"
  printf '%s\n' "==============================================================="
  warn "HexStrike's server has critical unpatched CVEs (RCE as root, missing auth)."
  warn "This installer keeps it on 127.0.0.1. Run it ONLY on a VM you control."
  printf '\n'

  detect_os
  check_git
  check_docker
  fetch_repo
  build_image
  run_container

  printf '\n'
  ok "Done."
  info "Server:   http://${BIND_ADDR}:${HEXSTRIKE_PORT}"
  info "Logs:     docker logs -f ${CONTAINER_NAME}"
  info "Stop:     docker stop ${CONTAINER_NAME}"
  info "Start:    docker start ${CONTAINER_NAME}"
  info "Remove:   docker rm -f ${CONTAINER_NAME}"
  print_mcp_config
  printf '\n'
  warn "Reminder: do not expose port ${HEXSTRIKE_PORT} beyond localhost. If you need"
  warn "remote access, use an SSH tunnel (ssh -L ${HEXSTRIKE_PORT}:127.0.0.1:${HEXSTRIKE_PORT} you@vm)."
}

main "$@"
