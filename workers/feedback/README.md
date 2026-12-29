# Feedback and usage worker

Small Cloudflare Worker behind two app features:

- `POST /report` receives in-app feedback and files a GitHub issue.
- `POST /pulse` receives one anonymous usage pulse per install per day
  (random install ID, app version, Mac type) so installs and active
  users can be counted. Only a hash of the ID is stored. Users can turn
  this off in the app under Settings, About, Privacy.
- `GET /dash` is the password-protected dashboard: total installs,
  active today, daily actives, version split, monthly history.

No secret lives in this code. The GitHub token and the dashboard
password are Cloudflare secrets, set by the owner only:

```bash
cd workers/feedback
npx wrangler secret put GITHUB_TOKEN
npx wrangler secret put DASHBOARD_PASSWORD
npx wrangler deploy
```

The KV namespace ID and D1 database ID in `wrangler.toml` are plain
identifiers, not credentials. They point at the owner's Cloudflare
account, so a fork must create its own KV namespace and D1 database
(schema in `schema.sql`) and put those IDs in instead.

Useful queries against the counts:

```bash
# Daily actives, last 30 days
npx wrangler d1 execute utilix-pulses --remote --command \
  "SELECT day, COUNT(DISTINCT install_hash) AS dau FROM pulses
   WHERE day >= date('now','-30 days') GROUP BY day ORDER BY day"

# Total installs ever
npx wrangler d1 execute utilix-pulses --remote --command \
  "SELECT COUNT(DISTINCT install_hash) AS installs FROM pulses"
```

History older than 60 days is folded into `monthly_rollups` by the
weekly cron, so the database stays small.
