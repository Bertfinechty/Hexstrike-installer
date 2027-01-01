# hexstrike-installer

One-file, interactive installer for [HexStrike AI](https://github.com/0x4m4/hexstrike-ai) on **Linux or macOS**. Companion to `pentagi-installer`.

`hexstrike-setup.sh` builds the HexStrike tool server in Docker (localhost-bound) and optionally wires a **local Ollama model** to drive it through `ollmcp`. It asks `[Y/n]` before every step.

```bash
chmod +x hexstrike-setup.sh
./hexstrike-setup.sh
```

## ⚠️ Security warning — read before running

The HexStrike server has critical, publicly reported, **unfixed** vulnerabilities:

| CVE | Severity | Issue |
|---|---|---|
| CVE-2025-35028 | 9.1 (Critical) | Command injection → remote code execution **as root** |
| CVE-2026-90619 | High | Command injection in the execute endpoint |
| CVE-2026-90620 | Medium | Missing authentication on the command endpoint |

Anyone who can reach the port effectively gets root on the host. The installer therefore maps the container to **`127.0.0.1` only** — never your LAN. **Run it inside a throwaway VM you control** (e.g. a Kali guest), against **authorized targets only**. For remote access use a tunnel:

```bash
ssh -L 8888:127.0.0.1:8888 you@your-vm
```

## How it fits together

HexStrike is **not** autonomous like PentAGI. PentAGI has its own agents that call an LLM; HexStrike is just a tool server with no LLM inside. The "AI" is whatever **MCP client** connects. To drive it with your Ollama box we add an MCP host (`ollmcp`) in the middle:

```
Ollama model (e.g. qwen2.5:7b on a LAN box)
      ▲  tool-calling over HTTP
      │
   ollmcp            ← MCP host: picks the model, launches the bridge
      │  stdio
      ▼
hexstrike_mcp.py     ← bridge, in its own venv (requests + mcp<2)
      │  REST
      ▼
HexStrike server     ← Docker container, 127.0.0.1:8888
```

## What the script does

1. Confirms the security caveat.
2. Detects macOS vs Debian/Kali/Linux; checks git + Docker/Compose.
3. Clones/updates the source.
4. Lets you pick a toolset (see below) and writes a generated `Dockerfile.hexstrike` + `docker-compose.hexstrike.yml` — **no third-party image is pulled**.
5. Builds from source and starts the container, bound to localhost.
6. (Optional) Wires Ollama: asks for the Ollama URL + model, makes the bridge venv, installs `ollmcp`, writes the MCP config and a `~/run-hexstrike-ai.sh` launcher.
7. Offers to launch a session.

### Toolset (`HEXSTRIKE_TOOLSET`)

- `all` (**default**) — `kalilinux/kali-rolling` + the full set of `kali-tools-*` category metapackages (information-gathering, vulnerability, web, database, passwords, reverse-engineering, exploitation, sniffing-spoofing, post-exploitation, forensics, fuzzing, crypto-stego). This is the 150+ tools HexStrike expects. **Multi-GB image; first build can take 20+ minutes.**
- `top10` — Kali base + `kali-tools-top10` only. Much smaller. `HEXSTRIKE_TOOLSET=top10 ./hexstrike-setup.sh`.
- `minimal` — `python:3.12-slim` + a few common tools (nmap, hydra, john). Smallest/fastest; most tools absent. `HEXSTRIKE_TOOLSET=minimal ./hexstrike-setup.sh`.

The Kali metapackages install with their recommended members (no `--no-install-recommends`), and any package unavailable on your arch is skipped rather than failing the build.

### Environment overrides

| Variable | Default | Purpose |
|---|---|---|
| `HEXSTRIKE_DIR` | `~/hexstrike-ai` | Where to clone |
| `HEXSTRIKE_PORT` | `8888` | Local port (still localhost-bound) |
| `HEXSTRIKE_TOOLSET` | `all` | `all`, `top10`, or `minimal` |
| `OLLAMA_URL` | `http://localhost:11434` | Ollama server (your LAN box, e.g. `http://192.168.1.211:11434`) |
| `OLLAMA_MODEL` | `qwen2.5:7b` | Model — must support tool calling |
| `ASSUME_YES` | unset | `1` = accept every default, no prompts |

## Using it

**Start an Ollama-driven session:**

```bash
~/run-hexstrike-ai.sh
# or a bigger model for the night:
OLLAMA_MODEL=qwen2.5:14b ~/run-hexstrike-ai.sh
```

Inside `ollmcp`, commands start with `/` (type them at the `model❯` prompt, not in a sentence):
- `/tools` — list and toggle the HexStrike tools. **A 7B model drowns in 150 tools** — enable only the handful you need per task.
- `/model` — switch model. `/help` — full list. `/quit` — exit.

Then just ask in plain English to scan/enumerate a target you own, and the model calls the tools.

**Manage the server** (from `~/hexstrike-ai`):

```bash
docker compose -f docker-compose.hexstrike.yml logs -f     # follow logs
docker compose -f docker-compose.hexstrike.yml down        # stop + remove
docker compose -f docker-compose.hexstrike.yml up -d       # start
docker compose -f docker-compose.hexstrike.yml build --no-cache   # rebuild
```

**Check the server is alive** (it has no web UI — `/` returns 404 by design):

```bash
curl http://127.0.0.1:8888/health      # -> {"status": "healthy", ...}
```

## Driving it from Claude Desktop / Cursor instead of Ollama

HexStrike is any-MCP-client. To use it from an MCP client directly (not Ollama), point the client at the bridge:

```json
{
  "mcpServers": {
    "hexstrike": {
      "command": "python3",
      "args": ["/path/to/hexstrike-ai/hexstrike_mcp.py", "--server", "http://127.0.0.1:8888"]
    }
  }
}
```

## Troubleshooting

- **`ollmcp: not found`** — it installed to `~/.local/bin`, which isn't on PATH. Run `uv tool update-shell` and open a new terminal (or `export PATH="$HOME/.local/bin:$PATH"`). The generated launcher already searches common locations.
- **`Error connecting to hexstrike: Connection closed` / "No Tools Available"** — the bridge crashed because `mcp` 2.x removed the `mcp.server.fastmcp` API the bridge uses. Fix the venv:
  ```bash
  ~/hexstrike-ai/.mcpvenv/bin/pip install "mcp>=1.2,<2"
  ```
  (Fresh runs of the current script already pin this.) Test the bridge directly — it should start and wait:
  ```bash
  ~/hexstrike-ai/.mcpvenv/bin/python ~/hexstrike-ai/hexstrike_mcp.py --server http://127.0.0.1:8888
  ```
  ollmcp's own logs are under `~/.config/ollmcp/logs/`.
- **`429 Too Many Requests` pulling an image** — Docker Hub's anonymous pull limit, counted per IP; common behind Tor/VPN/shared NAT. `docker login` with a free account raises it, or build with Tor off. (The script builds from source, so this only affects the base-image pull.)
- **`E: Unable to locate package <tool>`** — some tools (e.g. `nikto` on arm64 Debian) aren't in the repos. The build skips missing optional tools automatically; only the core build deps are mandatory.
- **Ollama unreachable from the Mac** — make sure Ollama on the LAN box listens on `0.0.0.0` (set `OLLAMA_HOST=0.0.0.0` in its service), not just localhost.

## Notes

- Not autonomous like PentAGI — it's a turn-by-turn tool-calling copilot. That's what HexStrike is.
- The bridge venv is deliberately tiny (`requests` + `mcp<2`); the heavy server deps live only inside the Docker image.
- This installer never weakens a safety control — it only restricts the network binding.
