---
name: db-manager
description: |
  Run read-only SQL against a private cloud database (MySQL / PostgreSQL on GCP Cloud SQL, AWS RDS / Aurora, or any DB sitting in a private subnet) by tunneling through gcloud IAP, Cloud SQL Auth Proxy, or AWS SSM Session Manager — never exposing the DB to the public internet.
  通过 gcloud IAP / Cloud SQL Proxy / AWS SSM 通道，对私网 MySQL / PostgreSQL（Cloud SQL、RDS、Aurora）执行只读 SQL，全程不把数据库暴露到公网。
  Trigger phrases: "query production database", "查生产数据库", "看一下 RDS / Cloud SQL", "连数据库跑一条 SQL", "DB 表里有多少行", "数据库 schema 是什么".
type: skill
version: 2.0.0
---

# db-manager

## When to use this skill

Use it when ALL of:

- The user wants to read data or schema from a managed cloud DB (MySQL or PostgreSQL).
- That DB is **on a private network** (private IP / private subnet). If it has a public endpoint, this skill is overkill — point them at `mysql` / `psql` directly.
- The user has either `gcloud` or `aws` CLI installed and authenticated.

Do **not** use it for:

- Writes / DDL / DML by default. `--allow-write` exists but requires explicit, in-chat user confirmation before invoking.
- Local databases (docker, sqlite, etc.) — no tunnel needed.
- Schema migration management — orthogonal concern.

## Decision tree

```
user wants to talk to a DB
├── DB is local / public endpoint → don't use this skill
└── DB is private
    ├── GCP
    │   ├── private-IP Cloud SQL & user has cloud-sql-proxy → GCP_TUNNEL_MODE=cloudsql_proxy
    │   └── otherwise (any private DB reachable from a bastion VM) → GCP_TUNNEL_MODE=iap_bastion (default)
    └── AWS
        ├── RDS/Aurora behind a VPC (most common)        → AWS_TUNNEL_MODE=ssm_remote_host (default)
        └── DB co-located on the SSM-managed instance     → AWS_TUNNEL_MODE=ssm_local
```

## Don't pre-flight by interrogating the user

If `.env.local` already exists, **run `./scripts/debug_connection.sh --env-file .env.local` first**. The script reports each missing piece (CLI, auth, env var, port, TCP, DB ping) in order. Only ask the user to fill gaps the script surfaces.

If `.env.local` does not exist, ask the user for the minimum 4 things to fill the template (cloud, engine, DB host, bastion / SSM target). Don't recite the full prerequisite list.

## Strong guarantees

- Read-only SQL only, unless `--allow-write` is passed AND the user has explicitly confirmed in chat.
- The guard blocks:
  - leading verbs outside `SELECT / SHOW / DESC[RIBE] / EXPLAIN / WITH`
  - multi-statement payloads (`SELECT 1; DROP TABLE x;`)
  - `EXPLAIN ANALYZE` / `EXPLAIN EXECUTE` (PostgreSQL executes the inner stmt)
  - `WITH ... (INSERT|UPDATE|DELETE|MERGE ...)` (writable CTE)
- Passwords flow through `--defaults-extra-file` / `PGPASSFILE` with mode 0600 — never on `argv`.
- Tunnel lifecycle is idempotent, port-readiness-checked, and cleaned up on SIGINT/TERM.
- Every query writes a line to `<skill>/.tmp/audit.jsonl` (timestamp, user, cloud, engine, SHA256 of SQL, allow_write flag).

## Workflow

```bash
# One-time
cp config/.env.example .env.local
$EDITOR .env.local

# End-to-end probe — run this whenever something feels off
./scripts/debug_connection.sh --env-file .env.local

# One-shot (tunnel auto-starts and auto-stops on exit / SIGINT)
./scripts/query.sh --env-file .env.local --sql "SELECT 1;"

# Long-lived session — many queries reuse one tunnel
./scripts/start_connection.sh --env-file .env.local
./scripts/query.sh --env-file .env.local --no-auto-connect --sql "..."
./scripts/query.sh --env-file .env.local --no-auto-connect --sql "..."
./scripts/stop_connection.sh --env-file .env.local
```

## Output contract (what to report back)

When relaying a query result, include:

- cloud + tunnel mode (e.g. `gcp/iap_bastion`, `aws/ssm_remote_host`, `gcp/cloudsql_proxy`)
- engine (`mysql` / `postgres`)
- the SQL that was executed (verbatim — short queries inline, long ones in a fenced block)
- row count
- any column that looks PII / business-sensitive → flag it; let the user decide whether to mask before pasting elsewhere

## Common failure modes and what to do

- `port not open: 127.0.0.1:13306` → tunnel didn't come up. Read `.tmp/tunnel_*.log`.
- `local port ... is already in use` → another tunnel / process owns that port. Stop it or pick another `DB_LOCAL_PORT`.
- `instance does not have IP of type "PUBLIC"` → using cloudsql_proxy without `--private-ip`. The bundled script already passes `--private-ip`; if you see this, you're on stale scripts.
- `multi-statement SQL is blocked` → guard caught a `;` in the payload. Split into separate `--sql` invocations.
- `EXPLAIN ANALYZE ... blocked` → use plain `EXPLAIN` (no `ANALYZE`) for plan inspection.
- `could not find default credentials` (GCP) → `gcloud auth application-default login`.
- `ExpiredToken` (AWS) → `aws sso login --profile <name>`.
- `SessionManagerPlugin is not found` → install `session-manager-plugin`.

## Out of scope

- Resolving sharded tables / cross-shard joins.
- Masking PII automatically.
- Streaming or paginating large result sets.
- Schema introspection beyond what `SHOW`/`information_schema` already gives you.
