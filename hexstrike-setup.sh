#!/usr/bin/env bash
#
# hexstrike-setup.sh — one-click, interactive installer for HexStrike AI on
# Linux or macOS. Builds the tool server in Docker (localhost-bound) and
# optionally wires a local Ollama model to drive it via ollmcp.
#
# Asks yes/no before each step. Run it:
#     chmod +x hexstrike-setup.sh && ./hexstrike-setup.sh
# or unattended (accept every default):
#     ASSUME_YES=1 ./hexstrike-setup.sh
#
# SECURITY: HexStrike's server has critical unpatched CVEs (RCE as root,
# missing auth). This installer maps it to 127.0.0.1 ONLY. Run it on a VM /
# machine you control, against authorized targets only.
#
set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults (override via env)
# ---------------------------------------------------------------------------
REPO_URL="${HEXSTRIKE_REPO:-https://github.com/0x4m4/hexstrike-ai.git}"
INSTALL_DIR="${HEXSTRIKE_DIR:-$HOME/hexstrike-ai}"
BIND_ADDR="127.0.0.1"
HEXSTRIKE_PORT="${HEXSTRIKE_PORT:-8888}"
CONTAINER_NAME="${HEXSTRIKE_CONTAINER:-hexstrike}"
TOOLSET="${HEXSTRIKE_TOOLSET:-all}"                  # all | top10 | minimal
OLLAMA_URL_DEFAULT="${OLLAMA_URL:-http://localhost:11434}"
OLLAMA_MODEL_DEFAULT="${OLLAMA_MODEL:-qwen2.5:7b}"
BRIDGE_VENV="$INSTALL_DIR/.mcpvenv"
SERVERS_JSON="$INSTALL_DIR/hexstrike-mcp-servers.json"
LAUNCHER="$HOME/run-hexstrike-ai.sh"

# ---------------------------------------------------------------------------
# Output + prompt helpers (read from /dev/tty so curl|bash still prompts)
# ---------------------------------------------------------------------------
c_reset=$'\033[0m'; c_grn=$'\033[32m'; c_ylw=$'\033[33m'; c_red=$'\033[31m'; c_cyn=$'\033[36m'; c_bold=$'\033[1m'
info() { printf '%s[*]%s %s\n' "$c_cyn" "$c_reset" "$*"; }
ok()   { printf '%s[+]%s %s\n' "$c_grn" "$c_reset" "$*"; }
warn() { printf '%s[!]%s %s\n' "$c_ylw" "$c_reset" "$*"; }
die()  { printf '%s[x]%s %s\n' "$c_red" "$c_reset" "$*" >&2; exit 1; }
hr()   { printf '%s\n' "---------------------------------------------------------------"; }
have() { command -v "$1" >/dev/null 2>&1; }

ask() {  # ask "Question?" [Y|N default] -> 0 for yes, 1 for no
  local q="$1" def="${2:-Y}" ans hint="[Y/n]"
  [ "$def" = "N" ] && hint="[y/N]"
  if [ "${ASSUME_YES:-0}" = "1" ]; then
    [ "$def" = "N" ] && return 1 || return 0
  fi
  printf '%s%s%s %s ' "$c_bold" "$q" "$c_reset" "$hint" > /dev/tty
  read -r ans < /dev/tty || ans=""
  ans="${ans:-$def}"
  case "$ans" in [Yy]*) return 0;; *) return 1;; esac
}
prompt_val() {  # prompt_val "Label" "default" -> echoes chosen value
  local label="$1" def="$2" ans
  if [ "${ASSUME_YES:-0}" = "1" ]; then printf '%s' "$def"; return; fi
  printf '%s %s[%s]%s: ' "$label" "$c_cyn" "$def" "$c_reset" > /dev/tty
  read -r ans < /dev/tty || ans=""
  printf '%s' "${ans:-$def}"
}

# ---------------------------------------------------------------------------
# Package-install helpers (auto-install missing requirements, with consent)
# ---------------------------------------------------------------------------
SUDO=""; [ "$(id -u)" -ne 0 ] && SUDO="sudo"
APT_UPDATED=0
apt_get() {  # apt_get pkg...   (updates the index once per run)
  if [ "$APT_UPDATED" != "1" ]; then $SUDO apt-get update && APT_UPDATED=1; fi
  $SUDO apt-get install -y "$@"
}
pkg_mgr() {
  if have apt-get; then echo apt
  elif [ "${OS:-}" = "macos" ] && have brew; then echo brew
  else echo none; fi
}
ensure_pkg() {  # ensure_pkg <cmd> <friendly> <pkg...>   (pkg names for apt; brew uses the first)
  local cmd="$1" name="$2"; shift 2
  if have "$cmd"; then ok "$name found."; return 0; fi
  warn "$name is not installed."
  ask "Install $name now?" Y || die "$name is required — install it and re-run."
  case "$(pkg_mgr)" in
    apt)  apt_get "$@" ;;
    brew) brew install "$1" ;;
    none) die "No package manager available to install $name automatically. Install it and re-run." ;;
  esac
  have "$cmd" || die "$name still not found after attempting install."
  ok "$name installed."
}

# ---------------------------------------------------------------------------
# Intro
# ---------------------------------------------------------------------------
hr
printf '%s  HexStrike AI — one-click installer (Docker + optional Ollama)%s\n' "$c_bold" "$c_reset"
hr
warn "HexStrike's server has critical unpatched CVEs (RCE as root, missing auth)."
warn "It will be bound to 127.0.0.1 only. Use a VM you control, authorized targets only."
ask "Understood — continue?" Y || die "Aborted."

# ---------------------------------------------------------------------------
# Platform
# ---------------------------------------------------------------------------
case "$(uname -s)" in
  Darwin) OS="macos" ;;
  Linux)
    OS="linux"
    if [ -r /etc/os-release ]; then . /etc/os-release
      case "${ID:-}${ID_LIKE:-}" in *debian*|*kali*|*ubuntu*) OS="debian" ;; esac
    fi ;;
  *) die "Unsupported OS: $(uname -s). Covers macOS and Debian/Kali/Linux." ;;
esac
info "Platform: $OS"

# ---------------------------------------------------------------------------
# Prerequisites
# ---------------------------------------------------------------------------
info "Checking requirements (I'll offer to install anything missing)..."
ensure_pkg git  git  git
ensure_pkg curl curl curl

# --- Docker engine + Compose (special: needs daemon + group handling) ---
if ! have docker; then
  warn "Docker is not installed."
  ask "Install Docker Engine + Compose now?" Y || die "Docker is required — install it and re-run."
  case "$(pkg_mgr)" in
    apt)
      apt_get docker.io
      # Compose: plugin if available, else the standalone v1 command.
      $SUDO apt-get install -y docker-compose-plugin 2>/dev/null \
        || $SUDO apt-get install -y docker-compose 2>/dev/null || true
      $SUDO systemctl enable --now docker 2>/dev/null || true
      ;;
    brew) die "On macOS, install Docker Desktop (https://www.docker.com/products/docker-desktop/), start it, then re-run." ;;
    none) die "No package manager available. Install Docker manually (https://docs.docker.com/engine/install/) and re-run." ;;
  esac
  have docker || die "Docker still not found after install."
  ok "Docker installed."
fi

# Daemon reachable without sudo? Otherwise fall back to sudo for this run.
PFX=""
if docker info >/dev/null 2>&1; then
  PFX=""
elif sudo docker info >/dev/null 2>&1; then
  warn "Your user isn't in the 'docker' group, so Docker needs sudo."
  if ask "Add $USER to the docker group now (takes effect after you log out/in)?" Y; then
    $SUDO usermod -aG docker "$USER" 2>/dev/null || true
    warn "Added — but it only applies to NEW logins. Using sudo for Docker this run."
  fi
  PFX="sudo "
else
  die "Docker daemon not reachable even with sudo. Start it: sudo systemctl start docker"
fi
DK="${PFX}docker"

# Compose: detect, else offer to install it (independent of the engine install,
# since the engine may already have been present without Compose).
if   $DK compose version >/dev/null 2>&1; then COMPOSE="$DK compose"
elif have docker-compose;                  then COMPOSE="${PFX}docker-compose"
else
  warn "Docker Compose is not installed."
  ask "Install Docker Compose now?" Y || die "Docker Compose is required — install it and re-run."
  case "$(pkg_mgr)" in
    apt)
      # 1) Official plugin via apt (works only if Docker's repo is configured).
      $SUDO apt-get install -y docker-compose-plugin 2>/dev/null || true
      # 2) If still missing, drop the Compose v2 plugin binary system-wide
      #    (/usr/local/lib/... so it's found whether docker runs as you or via sudo).
      if ! $DK compose version >/dev/null 2>&1; then
        info "Fetching the Docker Compose v2 plugin binary..."
        $SUDO mkdir -p /usr/local/lib/docker/cli-plugins
        $SUDO curl -fSL "https://github.com/docker/compose/releases/latest/download/docker-compose-linux-$(uname -m)" \
          -o /usr/local/lib/docker/cli-plugins/docker-compose \
          && $SUDO chmod +x /usr/local/lib/docker/cli-plugins/docker-compose \
          || warn "Couldn't fetch the plugin binary (network?)."
      fi
      # 3) Last resort: the distro's standalone docker-compose (v1).
      if ! $DK compose version >/dev/null 2>&1 && ! have docker-compose; then
        $SUDO apt-get install -y docker-compose 2>/dev/null || true
      fi
      ;;
    brew) die "On macOS, Docker Desktop includes Compose — install/start it and re-run." ;;
    none) die "No package manager available to install Compose. Install docker-compose-plugin manually and re-run." ;;
  esac
  if   $DK compose version >/dev/null 2>&1; then COMPOSE="$DK compose"
  elif have docker-compose;                  then COMPOSE="${PFX}docker-compose"
  else die "Couldn't install Docker Compose automatically. Install docker-compose-plugin or docker-compose and re-run."; fi
fi
ok "Docker + Compose ready ($COMPOSE)."

# ===========================================================================
# STEP 1 — Clone / update source
# ===========================================================================
hr
if ask "Clone/update the HexStrike source into $INSTALL_DIR?" Y; then
  if [ -d "$INSTALL_DIR/.git" ]; then
    git -C "$INSTALL_DIR" pull --ff-only || warn "Couldn't fast-forward; keeping existing checkout."
  else
    git clone --depth 1 "$REPO_URL" "$INSTALL_DIR"
  fi
  [ -f "$INSTALL_DIR/hexstrike_server.py" ] || die "hexstrike_server.py missing — unexpected repo layout."
  ok "Source in $INSTALL_DIR"
else
  [ -f "$INSTALL_DIR/hexstrike_server.py" ] || die "No existing source at $INSTALL_DIR — can't skip this."
  info "Using existing source."
fi

# ===========================================================================
# STEP 2 — Choose toolset + write Docker build files
# ===========================================================================
hr
# Env override wins; otherwise ask, defaulting to the full toolset.
if [ "${HEXSTRIKE_TOOLSET:-}" = "top10" ] || [ "${HEXSTRIKE_TOOLSET:-}" = "minimal" ]; then
  TOOLSET="$HEXSTRIKE_TOOLSET"
  info "Toolset (from env): $TOOLSET"
elif ask "Install the FULL tool set (Kali base, 150+ tools — several GB, slow first build)? No = minimal slim image." Y; then
  TOOLSET="all"
else
  TOOLSET="minimal"
fi
info "Toolset: $TOOLSET"
[ "$TOOLSET" = "all" ] && warn "Full toolset: the image is multi-GB and the first build can take 20+ minutes."

if ask "Write the Dockerfile + compose file into the clone?" Y; then
  # core_apt = build deps (always --no-install-recommends).
  # opt_apt  = the security tools; opt_flags decides whether apt pulls their
  #            recommended members too (needed for the Kali metapackages).
  case "$TOOLSET" in
    all)
      base="kalilinux/kali-rolling"
      core_apt="build-essential python3-dev python3-pip python3-venv libffi-dev libssl-dev pkg-config git curl ca-certificates"
      opt_apt="kali-tools-information-gathering kali-tools-vulnerability kali-tools-web kali-tools-database kali-tools-passwords kali-tools-reverse-engineering kali-tools-exploitation kali-tools-sniffing-spoofing kali-tools-post-exploitation kali-tools-forensics kali-tools-fuzzing kali-tools-crypto-stego"
      opt_flags=""               # pull recommended members of the metapackages
      ;;
    top10)
      base="kalilinux/kali-rolling"
      core_apt="build-essential python3-dev python3-pip python3-venv libffi-dev libssl-dev pkg-config git curl ca-certificates"
      opt_apt="kali-tools-top10"
      opt_flags=""
      ;;
    *)  # minimal
      base="python:3.12-slim"
      core_apt="build-essential python3-dev libffi-dev libssl-dev pkg-config git curl ca-certificates dnsutils nmap"
      opt_apt="whatweb hydra john"
      opt_flags="--no-install-recommends"
      ;;
  esac
  cat > "$INSTALL_DIR/Dockerfile.hexstrike" <<EOF
# Generated by hexstrike-setup.sh — builds HexStrike from source.
FROM ${base}
ENV DEBIAN_FRONTEND=noninteractive \\
    PIP_NO_CACHE_DIR=1 \\
    HEXSTRIKE_HOST=0.0.0.0 \\
    HEXSTRIKE_PORT=8888
# Core deps MUST succeed; tool packages are best-effort (missing ones skipped,
# so one unavailable package can't abort the whole build).
RUN apt-get update \\
 && apt-get install -y --no-install-recommends ${core_apt} \\
 && for pkg in ${opt_apt}; do \\
      echo "=== installing \$pkg ==="; \\
      apt-get install -y ${opt_flags} "\$pkg" \\
        || echo "[!] package '\$pkg' not available here — skipping"; \\
    done \\
 && apt-get clean && rm -rf /var/lib/apt/lists/*
WORKDIR /opt/hexstrike
COPY . /opt/hexstrike
RUN python3 -m pip install --break-system-packages --no-cache-dir \\
    "flask>=2.3,<4" "requests>=2.31,<3" "psutil>=5.9,<6" "fastmcp>=0.2,<1" \\
    "beautifulsoup4>=4.12,<5" "selenium>=4.15,<5" "webdriver-manager>=4,<5" \\
    "aiohttp>=3.8,<4" "mitmproxy>=9,<11"
RUN python3 -m pip install --break-system-packages --no-cache-dir \\
    "pwntools>=4.10,<5" "angr>=9.2,<10" "bcrypt==4.0.1" \\
 || echo "[!] Skipped heavy binary-analysis deps (angr/pwntools) — server still runs."
EXPOSE 8888
CMD ["python3", "hexstrike_server.py"]
EOF
  cat > "$INSTALL_DIR/docker-compose.hexstrike.yml" <<EOF
# Generated by hexstrike-setup.sh
services:
  hexstrike:
    build:
      context: .
      dockerfile: Dockerfile.hexstrike
    image: hexstrike-ai:local
    container_name: ${CONTAINER_NAME}
    restart: unless-stopped
    environment:
      HEXSTRIKE_HOST: "0.0.0.0"
      HEXSTRIKE_PORT: "8888"
    ports:
      - "${BIND_ADDR}:${HEXSTRIKE_PORT}:8888"
EOF
  ok "Build files written."
else
  [ -f "$INSTALL_DIR/docker-compose.hexstrike.yml" ] || warn "No compose file present — the build step will have nothing to use."
fi

# ===========================================================================
# STEP 3 — Build + run the server
# ===========================================================================
hr
if ask "Build the image and start the server now (first build is slow)?" Y; then
  ( cd "$INSTALL_DIR" && $COMPOSE -f docker-compose.hexstrike.yml build && $COMPOSE -f docker-compose.hexstrike.yml up -d )
  sleep 2
  if $DK ps --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
    ok "HexStrike is running on ${BIND_ADDR}:${HEXSTRIKE_PORT}"
  else
    warn "Container not running. Logs:"
    ( cd "$INSTALL_DIR" && $COMPOSE -f docker-compose.hexstrike.yml logs --tail 30 ) || true
    die "Startup failed — see logs above."
  fi
else
  info "Skipping build/run."
fi

# ===========================================================================
# STEP 4 — Optional: wire up a local Ollama model (ollmcp)
# ===========================================================================
hr
if ask "Wire up a local Ollama model to drive HexStrike (via ollmcp)?" Y; then
  OLLAMA_URL_IN="$(prompt_val 'Ollama server URL' "$OLLAMA_URL_DEFAULT")"
  OLLAMA_MODEL_IN="$(prompt_val 'Ollama model (must support tool calling)' "$OLLAMA_MODEL_DEFAULT")"

  # Reachability check (non-fatal).
  if curl -fsS --max-time 8 "$OLLAMA_URL_IN/api/tags" >/dev/null 2>&1; then
    ok "Ollama reachable at $OLLAMA_URL_IN"
  else
    warn "Couldn't reach $OLLAMA_URL_IN/api/tags. If it's a LAN box, make sure Ollama listens"
    warn "on 0.0.0.0 there. Continuing — you can fix the URL later in $LAUNCHER."
  fi

  # Bridge venv (hexstrike_mcp.py needs only requests + mcp).
  if ask "Create the bridge virtualenv and install its deps?" Y; then
    ensure_pkg python3 Python3 python3
    # venv creation needs python3-venv (+ ensurepip) on Debian/Ubuntu.
    if ! python3 -m venv "$BRIDGE_VENV" 2>/dev/null; then
      warn "python3 venv support is missing."
      if [ "$(pkg_mgr)" = "apt" ] && ask "Install python3-venv and python3-pip now?" Y; then
        apt_get python3-venv python3-pip
        rm -rf "$BRIDGE_VENV"; python3 -m venv "$BRIDGE_VENV"
      else
        die "Need python3-venv to build the bridge. Install it and re-run."
      fi
    fi
    "$BRIDGE_VENV/bin/python" -m pip install --quiet --upgrade pip
    # Pin mcp<2: hexstrike_mcp.py uses the v1 'mcp.server.fastmcp' API, which
    # mcp 2.x removed (renamed to MCPServer). mcp>=1.0.0 would grab 2.x and the
    # bridge would crash on import with "Connection closed".
    "$BRIDGE_VENV/bin/python" -m pip install --quiet requests "mcp>=1.2,<2"
    ok "Bridge deps installed."
  fi

  # Install ollmcp.
  if have ollmcp; then
    ok "ollmcp already installed."
  elif ask "Install ollmcp (the Ollama MCP host)?" Y; then
    if have uv; then
      uv tool install ollmcp || uv tool upgrade ollmcp || true
    elif have pipx; then
      pipx install ollmcp || true
    else
      # No uv/pipx — offer to install pipx (cleanest), else fall back to pip --user.
      if ask "Install pipx first (recommended, avoids polluting system Python)?" Y; then
        case "$(pkg_mgr)" in
          apt)  apt_get pipx ;;
          brew) brew install pipx ;;
        esac
        have pipx && { pipx ensurepath >/dev/null 2>&1 || true; pipx install ollmcp || true; }
      fi
      if ! have ollmcp; then
        python3 -m pip install --user ollmcp 2>/dev/null \
          || python3 -m pip install --user --break-system-packages ollmcp 2>/dev/null \
          || warn "Couldn't install ollmcp automatically. Try: $SUDO apt install -y pipx && pipx install ollmcp"
      fi
    fi
    have ollmcp || warn "ollmcp is likely in ~/.local/bin (not on PATH yet). Run: pipx ensurepath (or: uv tool update-shell), then open a new terminal. The launcher also searches there."
  fi

  # MCP server config + launcher.
  if ask "Write the MCP config and the run-hexstrike-ai.sh launcher?" Y; then
    cat > "$SERVERS_JSON" <<EOF
{
  "mcpServers": {
    "hexstrike": {
      "command": "$BRIDGE_VENV/bin/python",
      "args": ["$INSTALL_DIR/hexstrike_mcp.py", "--server", "http://${BIND_ADDR}:${HEXSTRIKE_PORT}"]
    }
  }
}
EOF
    cat > "$LAUNCHER" <<EOF
#!/usr/bin/env bash
# Launch the Ollama-driven HexStrike session.
# Override inline, e.g.  OLLAMA_MODEL=qwen2.5:14b $LAUNCHER
set -euo pipefail
OLLAMA_URL="\${OLLAMA_URL:-$OLLAMA_URL_IN}"
OLLAMA_MODEL="\${OLLAMA_MODEL:-$OLLAMA_MODEL_IN}"
SERVERS_JSON="$SERVERS_JSON"
OLLMCP="\$(command -v ollmcp 2>/dev/null || true)"
if [ -z "\$OLLMCP" ]; then
  for c in "\$HOME/.local/bin/ollmcp" /opt/homebrew/bin/ollmcp \\
           /Library/Frameworks/Python.framework/Versions/*/bin/ollmcp; do
    [ -x "\$c" ] && { OLLMCP="\$c"; break; }
  done
fi
[ -n "\$OLLMCP" ] || { echo "ollmcp not found. Run: uv tool update-shell (then new terminal)" >&2; exit 1; }
exec "\$OLLMCP" --host "\$OLLAMA_URL" --model "\$OLLAMA_MODEL" --servers-json "\$SERVERS_JSON"
EOF
    chmod +x "$LAUNCHER"
    ok "Wrote $SERVERS_JSON and $LAUNCHER"
  fi

  # Offer to launch.
  hr
  if ask "Start an Ollama-driven HexStrike session now?" N; then
    exec "$LAUNCHER"
  fi
else
  info "Skipping Ollama setup. You can drive HexStrike from any MCP client (Claude Desktop, Cursor, etc.)."
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
hr
ok "Done."
info "Server:   http://${BIND_ADDR}:${HEXSTRIKE_PORT}  (health: /health)"
info "Manage:   (cd $INSTALL_DIR && $COMPOSE -f docker-compose.hexstrike.yml [logs -f|down|up -d])"
[ -f "$LAUNCHER" ] && info "Ollama session:  $LAUNCHER"
warn "Keep port ${HEXSTRIKE_PORT} on localhost. Remote use: ssh -L ${HEXSTRIKE_PORT}:127.0.0.1:${HEXSTRIKE_PORT} you@host"
