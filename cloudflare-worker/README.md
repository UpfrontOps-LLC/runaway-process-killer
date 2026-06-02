# runaway-killer-monitor (Cloudflare Worker)

External cron monitor for the runaway-killer health endpoint. Pings every 10
minutes, posts to Discord when state changes from ok to down (or back).

## One-time setup

```bash
cd cloudflare-worker
npm install -g wrangler   # if you don't have it
wrangler login

# Create KV namespace for alert-debouncing state
wrangler kv:namespace create runaway-killer-state
# paste returned id into wrangler.toml under [[kv_namespaces]]

# Secrets
wrangler secret put HEALTH_URL
# paste: https://edge.upfrontops.cloud/runaway-killer-health/<token>/healthz
wrangler secret put DISCORD_WEBHOOK
# paste: https://discord.com/api/webhooks/...

wrangler deploy
```

## Manual probe

```bash
curl https://runaway-killer-monitor.<account>.workers.dev/
```

## Companion

A redundant GitHub Actions workflow at `.github/workflows/healthcheck.yml`
pings the same endpoint every 15 minutes and opens an incident issue on
failure. The two layers cover each other if one provider has an outage.
