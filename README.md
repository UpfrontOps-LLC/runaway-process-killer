# Runaway Process Killer

Automatic protection against runaway CPU and RAM processes on Ubuntu servers.
Prevents hosting-provider throttling by killing processes that pin a CPU at
high usage for an extended period, exhaust memory, or get orphaned.

## What it catches

| Layer | Tool | Trigger | Action |
|-------|------|---------|--------|
| RAM exhaustion | earlyoom | free memory drops below threshold | kill highest memory consumer |
| System-wide CPU saturation | monit + kill-top-cpu | system CPU above threshold for N cycles | restart top container or SIGTERM/SIGKILL top host process |
| Single-process CPU runaway | monit + kill-runaway-proc | one process at >= 80% lifetime-avg CPU for >= 30 min | SIGTERM then SIGKILL |
| Orphan claude | monit + kill-orphan-claude | claude process with no TTY or PPID=1 | kill process tree |
| Service drop | keepalive cron (every 2m) | monit or earlyoom not active | systemctl reset-failed + start |
| External outage | health timer + GH Actions + Cloudflare Worker | health endpoint stale, unhealthy, or unreachable | Discord ping and/or GH issue |

The per-process layer exists because a single process saturating one or two
cores on a multi-core box never trips a system-wide CPU threshold. That gap is
exactly how a `ugrep` running for 16 hours at 160% CPU drove the host into
hosting-provider CPU throttling on 2026-06-01.

## Requirements

- Ubuntu 20.04+ (tested on 24.04 LTS)
- Root access
- ~10 MB RAM overhead total

## Install

```bash
curl -fsSL https://git.upfrontops.cloud/upfrontops/runaway-process-killer/raw/branch/main/install.sh | sudo bash
```

Or clone and run:

```bash
git clone https://git.upfrontops.cloud/upfrontops/runaway-process-killer.git
cd runaway-process-killer
sudo ./install.sh
```

Override defaults via env vars before the install command, e.g.:

```bash
sudo RUNAWAY_CPU_PCT=90 RUNAWAY_ETIME_SECS=3600 ./install.sh
```

All thresholds live in `/etc/default/runaway-killer` after install.

## Status and logs

```bash
sudo /usr/local/bin/runaway-killer-healthcheck.sh   # JSON snapshot, exit 0 if all green
sudo monit summary
sudo systemctl status earlyoom monit runaway-killer-health.timer
journalctl --since '1 hour ago' | grep -E 'cpu-killer|earlyoom|orphan-claude|runaway-proc'
```

## Configuration

`/etc/default/runaway-killer` is the single source of thresholds. Each value
uses `${VAR:-default}` so command-line env overrides win for testing.

| Variable | Default | Effect |
|----------|---------|--------|
| `SYS_CPU_THRESHOLD` | 80 | system-wide CPU% that trips kill-top-cpu |
| `SYS_CPU_KILL_ROUNDS` | 3 | how many rounds kill-top-cpu loops |
| `SYS_CPU_KILL_COUNT` | 3 | how many top processes per round |
| `SYS_CPU_COOLDOWN` | 10 | seconds between rounds |
| `RUNAWAY_CPU_PCT` | 80 | per-process lifetime-avg CPU% trigger |
| `RUNAWAY_ETIME_SECS` | 1800 | per-process minimum elapsed time before kill |
| `PROTECTED_COMMS` | (see file) | pipe-separated comm names that are never killed |

To re-apply after editing:

```bash
sudo monit reload
sudo systemctl restart runaway-killer-health.timer
```

## External monitoring

The keepalive cron handles service-level failures (monit or earlyoom not
active). It does not catch the case where the host is unreachable or the
keepalive itself has been disabled.

Two redundant external monitors cover that, both pointed at the same secret
health URL served by Caddy:

### Health endpoint

The `runaway-killer-health.timer` systemd unit refreshes
`/var/www/runaway-killer-health/healthz.json` every 30 seconds. A Caddy route
serves it at a secret path. Install adds the file and timer; the Caddy
snippet lives at `caddy/edge-snippet.caddy` (paste into your edge `Caddyfile`,
generate your own token with `openssl rand -hex 16`).

### GitHub Actions (every 15 minutes)

`.github/workflows/healthcheck.yml` runs on a cron schedule and opens an
incident issue on failure, closes it on recovery. One-time setup:

```bash
gh secret set HEALTH_URL --body "https://edge.upfrontops.cloud/runaway-killer-health/<token>/healthz"
```

### Cloudflare Worker (every 10 minutes)

`cloudflare-worker/` is a deploy-ready Worker that pings the endpoint and
posts to a Discord webhook on state change. See `cloudflare-worker/README.md`.

Cadence rationale: hosting provider throttling kicks in around 90 minutes of
sustained overload. 10- and 15-minute cadence give 6 to 9 attempts to detect
and alert before the limit fires.

## Testing

```bash
# Dry-run per-process detector against current load
sudo DRY_RUN=1 /usr/local/bin/kill-runaway-proc.sh

# Loose thresholds, to confirm detection logic works at all
sudo RUNAWAY_CPU_PCT=5 RUNAWAY_ETIME_SECS=3600 DRY_RUN=1 /usr/local/bin/kill-runaway-proc.sh

# Run the existing full test suite (will stress the box)
sudo ./scripts/test.sh
```

## Uninstall

```bash
sudo ./uninstall.sh
```

## License

MIT. No warranty.
