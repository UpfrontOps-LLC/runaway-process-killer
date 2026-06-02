// runaway-killer healthcheck monitor (Cloudflare Worker).
// Cron-triggered ping of the edge healthz endpoint. On failure, posts to a
// Discord webhook. Runs every 10 minutes so we get 8+ attempts before the
// hosting provider's 90-minute CPU limit fires.
//
// Required wrangler secrets:
//   HEALTH_URL       e.g. https://edge.upfrontops.cloud/runaway-killer-health/<token>/healthz
//   DISCORD_WEBHOOK  Discord channel webhook URL for alerts
//
// Optional vars (wrangler.toml [vars]):
//   STALE_AFTER_SECS  default 120

const STATE_KEY = "last_state";

async function notifyDiscord(env, content) {
  if (!env.DISCORD_WEBHOOK) return;
  await fetch(env.DISCORD_WEBHOOK, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ content }),
  });
}

async function loadLastState(env) {
  if (!env.STATE) return "unknown";
  try {
    return (await env.STATE.get(STATE_KEY)) || "unknown";
  } catch {
    return "unknown";
  }
}

async function saveState(env, state) {
  if (!env.STATE) return;
  try {
    await env.STATE.put(STATE_KEY, state);
  } catch {}
}

async function probe(env) {
  if (!env.HEALTH_URL) {
    return { ok: false, reason: "HEALTH_URL secret missing" };
  }
  const staleAfter = parseInt(env.STALE_AFTER_SECS || "120", 10);

  let resp;
  try {
    resp = await fetch(env.HEALTH_URL, {
      method: "GET",
      cf: { cacheTtl: 0 },
      headers: { "User-Agent": "runaway-killer-monitor/1.0" },
      signal: AbortSignal.timeout(15_000),
    });
  } catch (e) {
    return { ok: false, reason: `fetch error: ${e.message}` };
  }
  if (resp.status !== 200) {
    return { ok: false, reason: `HTTP ${resp.status}` };
  }
  let payload;
  try {
    payload = await resp.json();
  } catch {
    return { ok: false, reason: "non-JSON body" };
  }
  if (payload.ok !== true) {
    const checks = payload.checks || {};
    const fails = Object.entries(checks)
      .filter(([_, v]) => v !== "active" && v !== "present")
      .map(([k, v]) => `${k}:${v}`)
      .join(",");
    return { ok: false, reason: `unhealthy ${fails}`, payload };
  }
  if (payload.ts) {
    const ageMs = Date.now() - Date.parse(payload.ts);
    if (ageMs / 1000 > staleAfter) {
      return {
        ok: false,
        reason: `stale by ${Math.round(ageMs / 1000)}s`,
        payload,
      };
    }
  }
  return { ok: true, payload };
}

async function runOnce(env) {
  const result = await probe(env);
  const prev = await loadLastState(env);
  const next = result.ok ? "ok" : "down";

  if (next === "down") {
    if (prev !== "down") {
      await notifyDiscord(
        env,
        `:rotating_light: runaway-killer DOWN on edge.upfrontops.cloud\nreason: \`${result.reason}\`\nhost will likely hit hosting CPU limit within ~90m if not remediated.\nRemediation: \`ssh edge && sudo /usr/local/bin/keepalive-critical.sh\``,
      );
    } else {
      await notifyDiscord(
        env,
        `:warning: runaway-killer still DOWN: \`${result.reason}\``,
      );
    }
  } else if (prev === "down") {
    await notifyDiscord(
      env,
      `:white_check_mark: runaway-killer RECOVERED on edge.upfrontops.cloud`,
    );
  }

  await saveState(env, next);
  return result;
}

export default {
  async scheduled(event, env, ctx) {
    ctx.waitUntil(runOnce(env));
  },
  async fetch(_req, env) {
    // Useful for manual probe: curl https://<worker-url>/
    const result = await runOnce(env);
    return new Response(JSON.stringify(result, null, 2), {
      status: result.ok ? 200 : 503,
      headers: { "Content-Type": "application/json" },
    });
  },
};
