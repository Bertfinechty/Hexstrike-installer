#!/usr/bin/env bash
#
# setup-hexstrike-ollama.sh
#
# Wires your local Ollama box up to drive HexStrike, the same spirit as the
# PentAGI + Ollama setup. Unlike PentAGI, HexStrike has no LLM inside it — it's
# just a tool server — so this installs an MCP *host* (ollmcp) that uses your
# Ollama model and calls HexStrike's tools.
#
#   Ollama (qwen2.5:7b on your Windows box)
#        ^  LAN, tool-calling
#        |
#     ollmcp  (MCP host on this Mac: chooses the model, launches the bridge)
#        |  stdio
#        v
#   hexstrike_mcp.py  (bridge, in its own venv)
#        |  REST
#        v
#   HexStrike server  (Docker, 127.0.0.1:8888)   <- from install-hexstrike.sh
#
# Run AFTER install-hexstrike.sh has the server up. Authorized testing only.
#
set -euo pipefail

# ---------------------------------------------------------------------------
# Config (override via env)
# ---------------------------------------------------------------------------
HEXSTRIKE_DIR="${HEXSTRIKE_DIR:-$HOME/hexstrike-ai}"
OLLAMA_URL="${OLLAMA_URL:-http://192.168.1.211:11434}"   # your Windows Ollama box
OLLAMA_MODEL="${OLLAMA_MODEL:-qwen2.5:7b}"               # must support tool calling
HEXSTRIKE_SERVER="${HEXSTRIKE_SERVER:-http://127.0.0.1:8888}"
BRIDGE_VENV="$HEXSTRIKE_DIR/.mcpvenv"
SERVERS_JSON="$HEXSTRIKE_DIR/hexstrike-mcp-servers.json"
LAUNCHER="$HOME/run-hexstrike-ai.sh"

c_reset=$'\033[0m'; c_grn=$'\033[32m'; c_ylw=$'\033[33m'; c_red=$'\033[31m'; c_cyn=$'\033[36m'
info() { printf '%s[*]%s %s\n' "$c_cyn" "$c_reset" "$*"; }
ok()   { printf '%s[+]%s %s\n' "$c_grn" "$c_reset" "$*"; }
warn() { printf '%s[!]%s %s\n' "$c_ylw" "$c_reset" "$*"; }
die()  { printf '%s[x]%s %s\n' "$c_red" "$c_reset" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------
# 1. Sanity checks
# ---------------------------------------------------------------------------
[ -f "$HEXSTRIKE_DIR/hexstrike_mcp.py" ] || die "hexstrike_mcp.py not found in $HEXSTRIKE_DIR — run install-hexstrike.sh first."
have python3 || die "python3 is required."

info "Checking the HexStrike server at $HEXSTRIKE_SERVER ..."
if curl -fsS --max-time 5 "$HEXSTRIKE_SERVER/health" >/dev/null 2>&1; then
  ok "HexStrike server is up."
else
  warn "Couldn't reach $HEXSTRIKE_SERVER/health — is the Docker container running?"
  warn "Start it:  (cd $HEXSTRIKE_DIR && docker compose -f docker-compose.hexstrike.yml up -d)"
fi

info "Checking the Ollama box at $OLLAMA_URL ..."
if tags=$(curl -fsS --max-time 8 "$OLLAMA_URL/api/tags" 2>/dev/null); then
  ok "Ollama reachable."
  if printf '%s' "$tags" | grep -q "\"$OLLAMA_MODEL\""; then
    ok "Model '$OLLAMA_MODEL' is present."
  else
    warn "Model '$OLLAMA_MODEL' not listed on that box. Pull it there with:  ollama pull $OLLAMA_MODEL"
  fi
else
  warn "Couldn't reach $OLLAMA_URL/api/tags. Make sure Ollama is running on the Windows box and"
  warn "that it listens on the LAN (set OLLAMA_HOST=0.0.0.0 there), then re-check."
fi

# ---------------------------------------------------------------------------
# 2. Bridge venv (hexstrike_mcp.py needs only: requests + mcp)
# ---------------------------------------------------------------------------
info "Creating the bridge virtualenv at $BRIDGE_VENV ..."
python3 -m venv "$BRIDGE_VENV"
"$BRIDGE_VENV/bin/python" -m pip install --quiet --upgrade pip
"$BRIDGE_VENV/bin/python" -m pip install --quiet requests "mcp>=1.0.0"
ok "Bridge deps installed (requests, mcp)."

# ---------------------------------------------------------------------------
# 3. Install ollmcp (the MCP host that speaks to Ollama)
# ---------------------------------------------------------------------------
if have ollmcp; then
  ok "ollmcp already installed."
else
  info "Installing ollmcp ..."
  if   have uv;   then uv tool install ollmcp
  elif have pipx; then pipx install ollmcp
  else
    warn "Neither uv nor pipx found; trying pip install --user."
    python3 -m pip install --user ollmcp 2>/dev/null \
      || python3 -m pip install --user --break-system-packages ollmcp \
      || die "Could not install ollmcp. Install uv (brew install uv) or pipx (brew install pipx), then re-run."
  fi
  have ollmcp || warn "ollmcp installed but not on PATH yet — you may need to open a new terminal (or add ~/.local/bin to PATH)."
fi

# ---------------------------------------------------------------------------
# 4. MCP server config pointing at the bridge venv
# ---------------------------------------------------------------------------
info "Writing MCP server config -> $SERVERS_JSON"
cat > "$SERVERS_JSON" <<EOF
{
  "mcpServers": {
    "hexstrike": {
      "command": "$BRIDGE_VENV/bin/python",
      "args": ["$HEXSTRIKE_DIR/hexstrike_mcp.py", "--server", "$HEXSTRIKE_SERVER"]
    }
  }
}
EOF
ok "Config written."

# ---------------------------------------------------------------------------
# 5. Launcher
# ---------------------------------------------------------------------------
info "Writing launcher -> $LAUNCHER"
cat > "$LAUNCHER" <<EOF
#!/usr/bin/env bash
# Launch the Ollama-driven HexStrike session.
# Override the model/host inline, e.g. OLLAMA_MODEL=qwen2.5:14b $LAUNCHER
set -euo pipefail
exec ollmcp \\
  --host "\${OLLAMA_URL:-$OLLAMA_URL}" \\
  --model "\${OLLAMA_MODEL:-$OLLAMA_MODEL}" \\
  --servers-json "$SERVERS_JSON"
EOF
chmod +x "$LAUNCHER"
ok "Launcher ready."

printf '\n'
ok "Setup complete."
info "Start a session:   $LAUNCHER"
info "  model:  $OLLAMA_MODEL   host: $OLLAMA_URL   tools: HexStrike via $HEXSTRIKE_SERVER"
printf '\n'
warn "Heads-up: HexStrike exposes 150+ MCP tools. A 7B model with a 32K context"
warn "will struggle to juggle them all. Inside ollmcp you can toggle tools on/off —"
warn "enable just the handful you need for a task. If it keeps misfiring, try a bigger"
warn "model on the Windows box (e.g. ollama pull qwen2.5:14b; it should fit ~12GB VRAM)."
warn "Authorized targets only — you're driving real tools, not a simulation."
