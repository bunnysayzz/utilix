/* Utilix in-app feedback intake + anonymous usage pulses.
 *
 * POST /report  {kind:"bug"|"feature", title, details, diagnostics?,
 *                installID?, reportUUID?}
 *   -> validates -> install-ID quota (3 / rolling 24h) + hashed-IP belt
 *      (10 / rolling 24h) -> reportUUID idempotency + exact-content
 *      duplicate check -> POST repos/bunnysayzz/utilix/issues
 *      (bug|enhancement label) -> {ok:true, issue_url} (codes only).
 *
 * POST /pulse  {installID, version, arch?}
 *   -> validates (512B cap, UUID-ish ID, dotted version, arch allowlist)
 *   -> hashed-IP belt (200 / rolling 24h, fail-open) -> D1 upsert into
 *      pulses(day, install_hash) with ON CONFLICT update (replays collapse,
 *      one row per install per UTC day) -> {ok:true} (codes only).
 *   Identity is the app's random install UUID, stored server-side as
 *   SHA-256 truncated to 16 hex chars. Raw IDs, IPs, and user agents are
 *   never stored. Updates/re-downloads keep the same ID, so they never
 *   double-count; wipe-reinstalls look new (inherent to anonymous counting,
 *   DAU/version numbers stay exact regardless).
 *   Weekly cron folds day-rows older than 60d into monthly_rollups, then
 *   prunes them (retention stays queryable forever, DB stays small).
 *
 * GET /dash  password-protected usage dashboard (Basic auth against the
 *   DASHBOARD_PASSWORD secret; 401 otherwise, no D1 touched until authed).
 *   Inline HTML+SVG, zero external requests: totals, DAU chart, version
 *   split, monthly history. Same data as the terminal SQL in PULSE.md.
 *
 * Both kinds ride one pipeline: bug -> `bug` label + [Bug] prefix,
 * feature -> `enhancement` + [Idea]. Only copy/labels differ.
 *
 * Abuse model (anonymous by design — no login, no API key in the app):
 *  - Primary: anonymous install ID (random UUID the app generates once),
 *    3 reports per rolling 24h. Rotating the ID costs a reinstall-grade
 *    effort; the IP belt catches cheap rotation.
 *  - Belt: SHA-256-hashed IP (truncated, 24h TTL, never logged, never
 *    returned), 10 per rolling 24h. Shared networks stay usable.
 *  - Idempotency: reportUUID per tap, hashed 24h — a retried tap returns
 *    the ORIGINAL issue_url without refiling (no double-file on timeout).
 *  - Duplicates: same install ID + same normalized content within 24h
 *    returns `duplicate` without filing a second issue.
 *  - Copy discipline: responses carry CODES only (client owns all copy),
 *    so no count, window, or IP is ever disclosed to the reporter.
 *  - Fail-closed on limit, fail-open on KV outage (a KV outage must not
 *    eat a user's first report). Missing/invalid installID (old builds)
 *    falls back to the IP belt only — old releases never hard-fail.
 *
 * Secrets: GITHUB_TOKEN (fine-grained PAT: bunnysayzz/utilix only,
 * Issues read+write) is a wrangler secret — never in this file, never
 * logged, never returned.
 *
 * Researched: GitHub create-issue REST docs (labels need push access —
 * the owner token has it), Cloudflare Workers KV pricing/limits docs +
 * the pmutua/contact-form-cloudflare-worker shape (CORS + per-IP
 * window + closed error codes). No request body is stored in KV — only
 * counters, hashes, and issue URLs.
 */

const OWNER = "bunnysayzz";
const REPO = "utilix";
const DAY_MS = 24 * 60 * 60 * 1000;
const MAX_PER_INSTALL_PER_DAY = 3;
const MAX_PER_IP_PER_DAY = 10;
const MAX_TITLE = 120;
const MAX_DETAILS = 4000;
const MAX_DIAG = 2000;
const KIND_LABEL = { bug: "bug", feature: "enhancement" };
const KIND_PREFIX = { bug: "[Bug]", feature: "[Idea]" };

// /pulse guardrails: one tiny anonymous ping per install per day.
// 200/IP/day is generous on purpose (campus NATs share egress IPs);
// the D1 unique index + ON CONFLICT upsert is the real dedupe.
const PULSE_MAX_BODY = 512;
const PULSE_MAX_PER_IP_PER_DAY = 200;
const PULSE_VERSION_RE = /^[0-9]{1,4}(\.[0-9]{1,4}){1,3}$/;
const PULSE_ARCHES = new Set(["", "arm64", "x86_64"]);

function json(status, obj) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: {
      "content-type": "application/json;charset=UTF-8",
      "access-control-allow-origin": "*",
    },
  });
}

function clientIP(request) {
  return (
    request.headers.get("CF-Connecting-IP") ||
    (request.headers.get("X-Forwarded-For") || "").split(",")[0].trim() ||
    "unknown"
  );
}

function cleanString(v, max) {
  if (typeof v !== "string") return null;
  const s = v.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, "").trim();
  if (!s) return null;
  return s.length > max ? s.slice(0, max) : s;
}

function cleanOptionalID(v) {
  if (typeof v !== "string") return null;
  const s = v.trim();
  // UUID-ish: app-generated install/report IDs only (no free text).
  if (!/^[A-Za-z0-9-]{8,64}$/.test(s)) return null;
  return s;
}

async function shaHex(s) {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(s)
  );
  return [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

/* Rolling-24h counter: {count, windowStart}. Resets when the window lapses
 * (kills the midnight boundary burst fixed buckets allow). Returns
 * {allowed, count}. Fail-open: any KV error allows (limit never eats a
 * real report on an outage). TTL 48h bounds storage. */
async function checkRollingQuota(kv, key, max) {
  const now = Date.now();
  let state = null;
  try {
    const raw = await kv.get(key);
    if (raw) state = JSON.parse(raw);
  } catch {
    return { allowed: true };
  }
  if (
    !state ||
    typeof state.count !== "number" ||
    typeof state.windowStart !== "number" ||
    now - state.windowStart >= DAY_MS
  ) {
    state = { count: 0, windowStart: now };
  }
  if (state.count >= max) return { allowed: false };
  state.count += 1;
  try {
    await kv.put(key, JSON.stringify(state), { expirationTtl: 172800 });
  } catch {
    // count write lost — the report still proceeds (fail open)
  }
  return { allowed: true };
}

/* Anonymous usage pulse: one row per install per UTC day in D1.
 * Closed error codes only. Fail-open on KV outage (belt skips, write
 * proceeds); D1 errors surface 502 so the client can stay silent and the
 * owner can see it (free-tier ceiling trips look exactly like this). */
async function handlePulse(request, env) {
  let text;
  try {
    text = await request.text();
  } catch {
    return json(400, { ok: false, error: "bad_json" });
  }
  if (!text || text.length > PULSE_MAX_BODY) {
    return json(400, { ok: false, error: "bad_json" });
  }
  let payload;
  try {
    payload = JSON.parse(text);
  } catch {
    return json(400, { ok: false, error: "bad_json" });
  }
  const installID = cleanOptionalID(payload && payload.installID);
  if (!installID) return json(400, { ok: false, error: "missing_fields" });
  const rawVersion =
    payload.version != null ? String(payload.version).trim() : "";
  if (!PULSE_VERSION_RE.test(rawVersion)) {
    return json(400, { ok: false, error: "bad_version" });
  }
  const rawArch = payload.arch != null ? String(payload.arch).trim() : "";
  const arch = PULSE_ARCHES.has(rawArch) ? rawArch : "";

  // Belt: hashed IP, generous cap (shared egress must stay usable).
  // Hash truncated, TTL-bounded, never logged or returned.
  try {
    const ipHash = (
      await shaHex(`utilix-pulse|${clientIP(request)}`)
    ).slice(0, 32);
    const q = await checkRollingQuota(
      env.FEEDBACK_RL,
      `pulse-ip:${ipHash}`,
      PULSE_MAX_PER_IP_PER_DAY
    );
    if (!q.allowed) return json(429, { ok: false, error: "rate_limited" });
  } catch {
    // fail open: KV outage skips the belt, the write proceeds
  }

  const hash = (await shaHex(`utilix-install|${installID}`)).slice(0, 16);
  const day = new Date().toISOString().slice(0, 10);
  const seenAt = Math.floor(Date.now() / 1000);
  try {
    await env.utilix_pulses
      .prepare(
        `INSERT INTO pulses (day, install_hash, version, arch, seen_at)
         VALUES (?1, ?2, ?3, ?4, ?5)
         ON CONFLICT (day, install_hash) DO UPDATE SET
           version = excluded.version, arch = excluded.arch,
           seen_at = excluded.seen_at`
      )
      .bind(day, hash, rawVersion, arch, seenAt)
      .run();
  } catch {
    return json(502, { ok: false, error: "store_unavailable" });
  }
  return json(200, { ok: true });
}

/* Dashboard: Basic-auth gate (DASHBOARD_PASSWORD secret). Timing-safe
 * compare; 401 carries no data and touches no D1/KV. */
function dashAuthed(request, env) {
  const want = (env.DASHBOARD_PASSWORD || "").trim();
  if (!want) return false;
  const hdr = request.headers.get("authorization") || "";
  if (!hdr.startsWith("Basic ")) return false;
  let given = "";
  try {
    given = atob(hdr.slice(6)).split(":").slice(1).join(":");
  } catch {
    return false;
  }
  if (given.length !== want.length) return false;
  let diff = 0;
  for (let i = 0; i < want.length; i++) diff |= want.charCodeAt(i) ^ given.charCodeAt(i);
  return diff === 0;
}

function dashUnauthorized() {
  return new Response("auth required", {
    status: 401,
    headers: { "www-authenticate": 'Basic realm="utilix-stats"' },
  });
}

const DASH_HTML = `<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Utilix usage</title>
<style>
body{font-family:-apple-system,system-ui,sans-serif;max-width:760px;margin:32px auto;padding:0 16px;color:#111}
.cards{display:flex;gap:12px;margin:16px 0}
.card{flex:1;border:1px solid #ddd;border-radius:10px;padding:12px 16px}
.card b{font-size:28px;display:block}
.card span{color:#666;font-size:13px}
table{border-collapse:collapse;width:100%;margin:12px 0}
td,th{border-bottom:1px solid #eee;padding:6px 8px;text-align:left;font-size:14px}
svg{width:100%;height:180px;background:#fafafa;border:1px solid #eee;border-radius:10px}
.btns button{margin-right:8px;padding:4px 12px;border:1px solid #ccc;background:#fff;border-radius:8px;cursor:pointer}
.btns button.on{background:#111;color:#fff;border-color:#111}
h2{font-size:16px;margin:24px 0 4px}
</style></head><body>
<h1>Utilix usage</h1>
<div class="cards">
<div class="card"><b id="t">–</b><span>total installs</span></div>
<div class="card"><b id="d">–</b><span>active today (UTC)</span></div>
<div class="card"><b id="a">–</b><span>7-day avg daily</span></div>
</div>
<div class="btns">
<button data-n="7">7d</button><button data-n="30" class="on">30d</button><button data-n="60">60d</button>
</div>
<svg id="c" viewBox="0 0 600 180" preserveAspectRatio="none"></svg>
<h2>Versions (trailing 7 days)</h2>
<table id="v"><tr><th>version</th><th>installs</th></tr></table>
<h2>Monthly history</h2>
<table id="m"><tr><th>month</th><th>installs seen</th><th>active days</th></tr></table>
<script>
let days=30;
async function load(){
 const r=await fetch('/dash/api/stats?days='+days);
 if(!r.ok){document.body.innerHTML='<p>failed to load ('+r.status+')</p>';return;}
 const s=await r.json();
 document.getElementById('t').textContent=s.total_installs;
 const byDay={}; s.dau.forEach(x=>byDay[x.day]=x.n);
 const today=new Date().toISOString().slice(0,10);
 document.getElementById('d').textContent=byDay[today]||0;
 const last7=s.dau.slice(-7), avg=last7.length?Math.round(last7.reduce((a,x)=>a+x.n,0)/last7.length):0;
 document.getElementById('a').textContent=avg;
 const svg=document.getElementById('c'), W=600, H=180, P=8;
 const vals=s.dau.map(x=>x.n), mx=Math.max(1,...vals);
 let pts=vals.map((v,i)=>{const x=vals.length<2?W/2:P+i*(W-2*P)/Math.max(1,vals.length-1);return x.toFixed(1)+','+(H-P-(v/mx)*(H-2*P)).toFixed(1);}).join(' ');
 svg.innerHTML='<polyline points="'+pts+'" fill="none" stroke="#111" stroke-width="2"/>';
 document.getElementById('v').innerHTML='<tr><th>version</th><th>installs</th></tr>'+s.versions.map(x=>'<tr><td>'+x.version+'</td><td>'+x.n+'</td></tr>').join('');
 document.getElementById('m').innerHTML='<tr><th>month</th><th>installs seen</th><th>active days</th></tr>'+s.monthly.map(x=>'<tr><td>'+x.month+'</td><td>'+x.installs+'</td><td>'+x.active_days+'</td></tr>').join('');
}
document.querySelectorAll('.btns button').forEach(b=>b.onclick=()=>{document.querySelectorAll('.btns button').forEach(x=>x.classList.remove('on'));b.classList.add('on');days=+b.dataset.n;load();});
load();
</script></body></html>`;

async function handleDashStats(request, env, url) {
  let days = parseInt(url.searchParams.get("days") || "30", 10);
  if (!Number.isFinite(days)) days = 30;
  days = Math.min(400, Math.max(1, days));
  const db = env.utilix_pulses;
  if (!db) return json(502, { ok: false, error: "store_unavailable" });
  try {
    const [dau, total, versions, monthly] = await db.batch([
      db.prepare(
        `SELECT day, COUNT(DISTINCT install_hash) AS n FROM pulses
         WHERE day >= date('now', '-' || ?1 || ' days') GROUP BY day ORDER BY day`
      ).bind(days),
      db.prepare(
        `SELECT COUNT(*) AS n FROM
         (SELECT install_hash FROM pulses UNION SELECT install_hash FROM monthly_rollups)`
      ),
      db.prepare(
        `SELECT version, COUNT(DISTINCT install_hash) AS n FROM pulses
         WHERE day >= date('now', '-7 days') GROUP BY version ORDER BY n DESC`
      ),
      db.prepare(
        `SELECT month, COUNT(*) AS installs, SUM(days_seen) AS active_days
         FROM monthly_rollups GROUP BY month ORDER BY month`
      ),
    ]);
    return new Response(
      JSON.stringify({
        dau: (dau.results || []).map((r) => ({ day: r.day, n: r.n })),
        total_installs: (total.results && total.results[0] && total.results[0].n) || 0,
        versions: (versions.results || []).map((r) => ({ version: r.version, n: r.n })),
        monthly: (monthly.results || []).map((r) => ({
          month: r.month, installs: r.installs, active_days: r.active_days,
        })),
      }),
      { headers: { "content-type": "application/json;charset=UTF-8" } }
    );
  } catch {
    return json(502, { ok: false, error: "store_unavailable" });
  }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === "OPTIONS") {
      return new Response(null, {
        status: 204,
        headers: {
          "access-control-allow-origin": "*",
          "access-control-allow-methods": "POST, OPTIONS",
          "access-control-allow-headers": "content-type",
          "access-control-max-age": "86400",
        },
      });
    }

    if (url.pathname === "/pulse" && request.method === "POST") {
      return handlePulse(request, env);
    }

    if (url.pathname === "/dash" && request.method === "GET") {
      if (!dashAuthed(request, env)) return dashUnauthorized();
      return new Response(DASH_HTML, {
        headers: { "content-type": "text/html;charset=UTF-8" },
      });
    }

    if (url.pathname === "/dash/api/stats" && request.method === "GET") {
      if (!dashAuthed(request, env)) return dashUnauthorized();
      return handleDashStats(request, env, url);
    }

    if (url.pathname !== "/report" || request.method !== "POST") {
      return json(404, { ok: false, error: "not_found" });
    }

    let payload;
    try {
      payload = await request.json();
    } catch {
      return json(400, { ok: false, error: "bad_json" });
    }

    const kind = payload && payload.kind;
    if (kind !== "bug" && kind !== "feature") {
      return json(400, { ok: false, error: "bad_kind" });
    }
    const title = cleanString(payload.title, MAX_TITLE);
    const details = cleanString(payload.details, MAX_DETAILS);
    if (!title || !details) {
      return json(400, { ok: false, error: "missing_fields" });
    }
    let diagnostics = "";
    if (payload.diagnostics != null) {
      const d = cleanString(payload.diagnostics, MAX_DIAG);
      if (d) diagnostics = d;
    }
    const installID = cleanOptionalID(payload.installID);
    const reportUUID = cleanOptionalID(payload.reportUUID);

    // Idempotency first (before quota burn): a retried tap returns the
    // original URL without refiling or spending quota.
    if (reportUUID) {
      try {
        const prior = await env.FEEDBACK_RL.get(`idem:${reportUUID}`);
        if (prior) {
          let issueUrl = "";
          try {
            issueUrl = JSON.parse(prior).issue_url || "";
          } catch {
            // corrupt record — fall through and re-file
          }
          if (issueUrl) return json(200, { ok: true, issue_url: issueUrl });
        }
      } catch {
        // fail open: KV outage skips dedup, report proceeds
      }
    }

    // Primary quota: 3 / rolling 24h per install ID. Missing ID (old
    // builds) skips to the IP belt — old releases never hard-fail.
    if (installID) {
      const q = await checkRollingQuota(
        env.FEEDBACK_RL,
        `id3:${installID}`,
        MAX_PER_INSTALL_PER_DAY
      );
      if (!q.allowed) return json(429, { ok: false, error: "rate_limited" });
    }

    // Belt: hashed IP, 10 / rolling 24h. Hash truncated, 24h TTL, never
    // logged or returned — the reporter only ever sees the generic code.
    try {
      const ipHash = (await shaHex(`utilix-feedback|${clientIP(request)}`)).slice(
        0,
        32
      );
      const q = await checkRollingQuota(
        env.FEEDBACK_RL,
        `ip3:${ipHash}`,
        MAX_PER_IP_PER_DAY
      );
      if (!q.allowed) return json(429, { ok: false, error: "rate_limited" });
    } catch {
      // fail open
    }

    // Exact-content duplicate (same install, normalized content, 24h):
    // no second issue. Different content always proceeds (cap-bounded).
    const contentKey = installID
      ? `dup:${installID}:${await shaHex(
          `${kind}|${title.toLowerCase()}|${details}`
        ).then((h) => h.slice(0, 32))}`
      : null;
    if (contentKey) {
      try {
        if (await env.FEEDBACK_RL.get(contentKey)) {
          return json(200, { ok: false, error: "duplicate" });
        }
      } catch {
        // fail open
      }
    }

    const issueTitle = `${KIND_PREFIX[kind]} ${title}`.slice(0, MAX_TITLE + 7);
    const issueBody = diagnostics
      ? `${details}\n\n---\n${diagnostics}`
      : details;

    let gh;
    try {
      gh = await fetch(
        `https://api.github.com/repos/${OWNER}/${REPO}/issues`,
        {
          method: "POST",
          headers: {
            Accept: "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "Content-Type": "application/json",
            Authorization: `Bearer ${env.GITHUB_TOKEN}`,
            "User-Agent": "utilix-feedback-worker",
          },
          body: JSON.stringify({
            title: issueTitle,
            body: issueBody,
            labels: [KIND_LABEL[kind]],
          }),
        }
      );
    } catch {
      return json(502, { ok: false, error: "upstream_unreachable" });
    }

    if (gh.status === 201 || gh.status === 200) {
      let issueUrl = "";
      try {
        const created = await gh.json();
        issueUrl = (created && created.html_url) || "";
      } catch {
        // body unreadable but created — still success
      }
      try {
        if (reportUUID) {
          await env.FEEDBACK_RL.put(
            `idem:${reportUUID}`,
            JSON.stringify({ issue_url: issueUrl }),
            { expirationTtl: 86400 }
          );
        }
        if (contentKey) {
          await env.FEEDBACK_RL.put(contentKey, "1", { expirationTtl: 86400 });
        }
      } catch {
        // bookkeeping lost — the issue is already filed, still success
      }
      return json(200, { ok: true, issue_url: issueUrl });
    }
    if (gh.status === 403 || gh.status === 429) {
      return json(502, { ok: false, error: "upstream_limited" });
    }
    return json(502, { ok: false, error: "upstream_error" });
  },

  /* Weekly retention: fold day-rows older than 60d into monthly_rollups,
   * then prune them. DAU/install/version history stays queryable forever;
   * raw detail stays 60 days; the DB never grows unbounded. */
  async scheduled(event, env) {
    const db = env.utilix_pulses;
    if (!db) return;
    await db.batch([
      db.prepare(
        `INSERT INTO monthly_rollups (month, install_hash, days_seen, last_version)
         SELECT substr(day, 1, 7), install_hash, COUNT(*),
           (SELECT p2.version FROM pulses p2
             WHERE substr(p2.day, 1, 7) = substr(pulses.day, 1, 7)
               AND p2.install_hash = pulses.install_hash
             ORDER BY p2.day DESC LIMIT 1)
         FROM pulses
         WHERE day < date('now', '-60 days')
         GROUP BY substr(day, 1, 7), install_hash
         ON CONFLICT (month, install_hash) DO UPDATE SET
           days_seen = days_seen + excluded.days_seen,
           last_version = excluded.last_version`
      ),
      db.prepare(`DELETE FROM pulses WHERE day < date('now', '-60 days')`),
    ]);
  },
};
