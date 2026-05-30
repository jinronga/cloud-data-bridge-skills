# cloud-data-bridge

A reusable bridge between your laptop / CI pipeline / ops scripts and **private-network data stores** in **GCP** and **AWS** — without ever exposing the data store to the public internet.

Use it from:

- A developer shell, to inspect or query a production database safely
- A CI/CD job, to run a migration check, a smoke query, or a cache health probe
- A Claude Code session, where the bundled `SKILL.md` makes each module model-invocable

Each module ships with:

- Bash scripts that wrap the cloud CLI to establish a secure, scoped tunnel
- A `.env.example` for credentials and target wiring
- Read-only safeguards by default (writes require an explicit flag)
- A `SKILL.md` for Claude Code / Anthropic Agent SDK consumption
- An audit trail at `<module>/.tmp/audit.jsonl` (per query / exec / tunnel lifecycle event)

The two modules share a single implementation of tunnel lifecycle, provider
adapters, read-only guards, and audit logging — under [`common-lib/`](./common-lib).
Adding a third module is "implement an `engine.sh` + write a SKILL.md".

## Modules

| Module | Purpose | Engines |
| ---- | ---- | ---- |
| [`db-manager`](./db-manager) | Connect to and query a managed SQL database over a private-network tunnel | MySQL, PostgreSQL |
| [`redis-manager`](./redis-manager) | Run Redis commands against a managed Redis instance (standalone or cluster) | Redis 5+ (Cluster compatible) |

## Supported tunnels

| Cloud | Tunnel mechanism | Required CLI |
| ---- | ---- | ---- |
| GCP  | IAP TCP forwarding through a bastion VM, or Cloud SQL Auth Proxy | `gcloud`, optionally `cloud-sql-proxy` |
| AWS  | SSM Session Manager port forwarding (no public bastion needed) | `aws` CLI with Session Manager Plugin |

Pick the cloud per `.env` file — the scripts dispatch internally.

## Quick start

```bash
# Pick a module
cd db-manager     # or: cd redis-manager

# Copy the example config and fill it in
cp config/.env.example .env.local
$EDITOR .env.local

# Verify the path end-to-end
./scripts/debug_connection.sh --env-file .env.local

# Run a query (db-manager)
./scripts/query.sh --env-file .env.local --sql "SELECT 1;"

# Or a Redis command (redis-manager)
./scripts/exec.sh --env-file .env.local -- PING
```

Each module's own `README.md` covers prerequisites, IAM, and troubleshooting.

## Use in CI/CD

The scripts are plain Bash + `gcloud` / `aws` — no interactive prompts, suitable for headless pipelines. A typical job:

```yaml
# pseudo-yaml — adapt to your CI provider
steps:
  - run: |
      # 1. Authenticate to the cloud (workload identity / OIDC / static creds)
      gcloud auth activate-service-account --key-file="$GCP_SA_KEY"
      # 2. Materialize an env file from CI secrets
      envsubst < ci/cloud-data-bridge.env.tpl > .env.ci
      # 3. Run the check
      ./cloud-data-bridge/db-manager/scripts/query.sh \
        --env-file .env.ci \
        --sql "SELECT COUNT(*) FROM migration_history WHERE applied = 0;"
```

For automation specifically:

- Set a unique `DB_LOCAL_PORT` per concurrent job to avoid port collisions on shared runners.
- Treat `.env.ci` as a secret; never log it.
- Pin the tunnel mode (`GCP_TUNNEL_MODE`, `AWS_TUNNEL_MODE`) explicitly rather than relying on defaults.

## Use as Claude Code skills

Symlink each module into your skills directory:

```bash
mkdir -p ~/.claude/skills
ln -s "$(pwd)/db-manager"    ~/.claude/skills/db-manager
ln -s "$(pwd)/redis-manager" ~/.claude/skills/redis-manager
```

You do **not** need to symlink `common-lib` separately — each script uses
`cd -P` to resolve through the skill's symlink back to this repo and then
sources `../common-lib/`. Just keep `db-manager`, `redis-manager`, and
`common-lib` as sibling directories.

Claude will pick up each `SKILL.md` automatically.

## Development checks

Run the same checks locally that CI runs:

```bash
make test
# or directly:
./scripts/test.sh
```

The check suite runs Bash syntax validation, error-level `shellcheck` findings
when installed, the read-only guard tests, tunnel lifecycle tests, and provider
command-assembly tests with fake `aws` / `gcloud` / `cloud-sql-proxy` shims.
The provider tests do not contact cloud APIs. To tighten shellcheck locally,
run `SHELLCHECK_FLAGS="-S warning" ./scripts/test.sh`.

## Layout

```
cloud-data-bridge/
├── common-lib/                shared by both modules — sourced via cd -P
│   ├── core.sh                env loading, logging, require_cmd / require_env
│   ├── tunnel.sh              PID/log per (env-file, local-port), port-ready probe, SIGTERM cleanup
│   ├── guards.sh              read-only SQL guard, two-level Redis allowlist
│   ├── audit.sh               JSONL audit log
│   ├── init.sh                source-once entry point
│   └── providers/{gcp,aws}.sh tunnel + bastion-exec implementations
├── db-manager/                MySQL / PostgreSQL
│   ├── SKILL.md               model-facing
│   ├── README.md              human-facing (this file's sibling)
│   ├── config/.env.example
│   └── scripts/{debug,start,stop,query}_connection.sh + lib/engine.sh
└── redis-manager/             Redis (standalone or Cluster)
    └── …same shape…
```

## Design principles

1. **Private by default** — never assume a data store has a public IP.
2. **Cloud-CLI native** — reuse the user's existing `gcloud` / `aws` auth instead of inventing a secret store.
3. **Read-only is the default mode** — every script blocks writes unless explicitly opted in. The guard is intentionally narrow (subcommand-aware on Redis, comment-stripping + multi-statement-aware on SQL).
4. **No business logic** — modules know how to *connect* and *execute*; they don't know about your schema, sharding, or key prefixes.
5. **Idempotent tunnel lifecycle** — `start` is a no-op if already running; `stop` is a no-op if not. PID/log paths are derived from `(env-file, local-port)` so two concurrent sessions don't clash.
6. **Same shape across modules** — `start_connection` / `stop_connection` / `debug_connection` plus the engine-specific verb (`query` for SQL, `exec` for Redis). One change in `common-lib/` propagates to both.
7. **Auditable** — every query/exec/tunnel event lands in `.tmp/audit.jsonl` with timestamp, user, cloud, action, allow_write flag, payload SHA-256, and a short preview.

## Known limitations / not yet implemented

Deliberately deferred — not blockers for current use, but worth knowing:

- **No real cloud integration tests.** CI uses fake cloud CLI shims and verifies command assembly, but it does not open real GCP IAP, Cloud SQL Proxy, or AWS SSM tunnels.
- **No Azure provider.** Only `CLOUD_PROVIDER=gcp|aws`. Adding `common-lib/providers/azure.sh` (Bastion / Private Link) would be additive — no changes needed in the engines.
- **DB engines limited to MySQL / PostgreSQL.** No MongoDB, no SQL Server, no DynamoDB. Each would need its own `lib/engine.sh` with a different read-only guard (Mongo aggregation `$out`/`$merge` stages would need careful handling).
- **No PII-masking layer.** The output contract asks the model to flag sensitive-looking columns, but there's no automatic redaction. Add a project-specific layer on top if you need it.
- **No pagination / streaming.** Large result sets stream straight to stdout. Adding `--limit-rows` / chunked output to `query.sh` is straightforward but hasn't been done.

## License

[MIT](./LICENSE)
