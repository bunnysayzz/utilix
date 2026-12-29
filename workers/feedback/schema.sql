-- Utilix anonymous usage pulses (one row per install per UTC day).
-- Privacy: install_hash is SHA-256(UUID) truncated to 16 hex chars (64-bit,
-- collision-proof at this scale); raw IDs, IPs, and user agents are never
-- stored. Day-partitioned so retention pruning is one DELETE.
CREATE TABLE IF NOT EXISTS pulses (
  day TEXT NOT NULL,              -- YYYY-MM-DD UTC
  install_hash TEXT NOT NULL,     -- sha256 hex[:16] of utilix.feedbackInstallID
  version TEXT NOT NULL,          -- marketing version, e.g. 1.0.35
  arch TEXT NOT NULL DEFAULT '',  -- arm64 | x86_64
  seen_at INTEGER NOT NULL,       -- unix seconds of last write
  PRIMARY KEY (day, install_hash)
) WITHOUT ROWID;

-- Long-term history: the weekly cron folds day-rows older than 60 days into
-- these per-install month rows, then prunes the raw rows. DAU history,
-- installs, and version adoption stay queryable forever; the DB stays small.
CREATE TABLE IF NOT EXISTS monthly_rollups (
  month TEXT NOT NULL,            -- YYYY-MM
  install_hash TEXT NOT NULL,
  days_seen INTEGER NOT NULL,
  last_version TEXT NOT NULL,
  PRIMARY KEY (month, install_hash)
) WITHOUT ROWID;
