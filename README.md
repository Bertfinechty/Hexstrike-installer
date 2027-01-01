# hexstrike-installer

One-click, Docker-based installer for [HexStrike AI](https://github.com/0x4m4/hexstrike-ai), in the same style as `pentagi-installer`. Targets macOS and Debian/Kali.

HexStrike is an MCP server that exposes 150+ security tools to an AI client (Claude Desktop, Cursor, VS Code, etc.). This installer clones the repo, builds it in Docker, and runs the server **bound to `127.0.0.1` only**.

## ⚠️ Security warning — read before running

The HexStrike server has critical, publicly reported vulnerabilities with **no confirmed upstream fix**:

| CVE | Severity | Issue |
|---|---|---|
| CVE-2025-35028 | 9.1 (Critical) | Command injection → remote code execution **as root** on the server host |
| CVE-2026-90619 | High | Command injection in the execute endpoint |
| CVE-2026-90620 | Medium | Missing authentication on the command endpoint |

Because anyone who can reach the port effectively gets root on the host, this installer:

- binds the container to `127.0.0.1` only — never `0.0.0.0` or your LAN;
- sets `--restart unless-stopped` so it survives reboots but stays local.

**Run it only inside a throwaway VM you control** (e.g. a Kali guest in Parallels). Do not expose port 8888 to your network or the internet. For remote access use an SSH tunnel:

```
ssh -L 8888:127.0.0.1:8888 you@your-vm
```

Authorized testing only — stay in scope.

## Requirements

- Docker (Docker Desktop on macOS; `docker.io` on Debian/Kali)
- git
- Python 3 on the **client** side, for the MCP bridge (`hexstrike_mcp.py`)

## Usage

```bash
chmod +x install-hexstrike.sh
./install-hexstrike.sh
```

### Options (environment variables)

| Variable | Default | Purpose |
|---|---|---|
| `HEXSTRIKE_DIR` | `~/hexstrike-ai` | Where to clone the source |
| `HEXSTRIKE_PORT` | `8888` | Local port (still localhost-bound) |
| `HEXSTRIKE_CONTAINER` | `hexstrike` | Container name |
| `HEXSTRIKE_REPO` | upstream | Clone from a fork if you prefer |

Example:

```bash
HEXSTRIKE_PORT=9999 ./install-hexstrike.sh
```

## Managing the container

```bash
docker logs -f hexstrike     # follow logs
docker stop hexstrike        # stop
docker start hexstrike       # start
docker rm -f hexstrike       # remove
```

## Connecting an AI client

After install, the script prints an MCP config block. It points your client at
`http://127.0.0.1:8888` via the repo's `hexstrike_mcp.py` bridge. Install the
bridge's Python deps on the client side:

```bash
cd ~/hexstrike-ai
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt
```

## Notes

- If the repo ships a `Dockerfile`, the script builds from it (pulling in the bundled tools). If not, it falls back to the third-party image `dennisleetw/hexstrike-ai:latest` — verify you trust it before using.
- This installer does not disable or weaken any safety control; it only restricts the network binding.
