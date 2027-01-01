# hexstrike-installer

One-click, Docker-based installer for [HexStrike AI](https://github.com/0x4m4/hexstrike-ai), in the same style as `pentagi-installer`. Targets macOS and Debian/Kali.

HexStrike is an MCP server that exposes 150+ security tools to an AI client (Claude Desktop, Cursor, VS Code, etc.). The official `0x4m4/hexstrike-ai` repo ships **no Dockerfile** — it's a plain Python app. This installer therefore **generates its own Dockerfile + docker-compose from the real source and builds locally**. No third-party image is pulled, so there's nothing to hit Docker Hub's anonymous pull rate-limit (the `429 Too Many Requests` you'll see if you pull an image behind Tor, a VPN, or shared NAT). The server runs **bound to `127.0.0.1` only** on the host.

### Toolset

The Dockerfile base is chosen by `HEXSTRIKE_TOOLSET`:

- `minimal` (default) — `python:3.12-slim` plus a small common toolset (nmap, nikto, hydra, john, whatweb). Small and fast; most of the 150+ tools are absent.
- `kali` — `kalilinux/kali-rolling` + `kali-tools-top10`. Large download, but the real toolset HexStrike expects. Since you already run Kali, this is the one to use for real work: `HEXSTRIKE_TOOLSET=kali ./install-hexstrike.sh`.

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
| `HEXSTRIKE_TOOLSET` | `minimal` | `minimal` (slim base) or `kali` (full toolset) |

Example:

```bash
HEXSTRIKE_PORT=9999 ./install-hexstrike.sh
```

## Managing the container

From inside the clone (`~/hexstrike-ai`):

```bash
docker compose -f docker-compose.hexstrike.yml logs -f    # follow logs
docker compose -f docker-compose.hexstrike.yml down       # stop + remove
docker compose -f docker-compose.hexstrike.yml up -d      # start
docker compose -f docker-compose.hexstrike.yml build --no-cache   # rebuild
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

- The script generates `Dockerfile.hexstrike` and `docker-compose.hexstrike.yml` inside the clone and builds from the real source. It pulls no pre-built HexStrike image.
- Core Python deps (flask, fastmcp, selenium, etc.) are required; the heavy binary-analysis deps (angr, pwntools) are best-effort so a wheel failure can't break the build — the server still runs without them.
- Likewise the extra apt security tools install best-effort: a package that doesn't exist on your arch/release (e.g. `nikto` isn't in Debian's repos on arm64 Macs) is skipped with a warning instead of aborting the build. Only the core build deps are mandatory.
- Behind Tor/VPN, base-image or pip/apt fetches may be slow or occasionally blocked at the exit node. If a Docker Hub pull 429s, run `docker login` with a free account (raises the limit from the per-IP anonymous tier to your account), or build with Tor off.
- This installer does not disable or weaken any safety control; it only restricts the network binding.
