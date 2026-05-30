---
name: redis-manager
description: |
  Run read-only Redis commands against a private managed Redis (GCP Memorystore, AWS ElastiCache) — standalone or Cluster — by tunneling through gcloud IAP or AWS SSM Session Manager. Never exposes Redis to the public internet.
  通过 gcloud IAP / AWS SSM 通道，对私网 Redis（Memorystore / ElastiCache，单点或 Cluster）执行只读命令，全程不把 Redis 暴露到公网。
  Trigger phrases: "check redis", "看一下 redis", "查缓存", "redis 里这个 key 是什么", "看 cluster 节点", "看 INFO replication".
type: skill
version: 2.0.0
---

# redis-manager

## When to use this skill

Use it when ALL of:

- The user wants to inspect a managed Redis (read keys / TTL / INFO / cluster topology).
- That Redis is on a private network (no public endpoint).
- The user has either `gcloud` or `aws` CLI installed and authenticated.

Do **not** use it for:

- Mutations (`SET`/`DEL`/`EXPIRE`/`FLUSHDB`/...) by default. `--allow-write` exists but requires explicit, in-chat user confirmation.
- Pub/sub subscribe loops, `MONITOR`, `DEBUG` — these block or destabilize the server and are refused even with `--allow-write` reflexively in mind (use a dedicated terminal).
- Local / docker Redis — no tunnel needed.

## Decision tree

```
user wants to talk to managed Redis
├── single-node (standalone)   → REDIS_EXEC_MODE=local  (the default)
└── Redis Cluster              → REDIS_EXEC_MODE=bastion
    │   (MOVED/ASK redirects reference per-shard private IPs which a single
    │    local port-forward can't reach; running redis-cli on the bastion
    │    side-steps this entirely.)
    │
    └── If the user specifically wants one shard only (no cross-slot work)
        → local is fine; remember to use the right -p / hash tag
```

## Don't pre-flight by interrogating the user

If `.env.local` already exists, **run `./scripts/debug_connection.sh --env-file .env.local` first**. The script reports each missing piece in order. Only ask the user for what the script surfaces as missing.

If `.env.local` does not exist, ask for the minimum 4 things to fill it (cloud, REDIS_REMOTE_HOST, single/cluster, bastion / SSM target). Don't recite the full prerequisite list.

## Strong guarantees

- Read-only commands only, unless `--allow-write` is passed AND the user has explicitly confirmed in chat.
- The guard uses a **two-level allowlist**:
  - Pure-read commands (`GET`, `MGET`, `HGETALL`, `LRANGE`, `ZRANGE`, `XRANGE`, `SCAN`, ...) are allowed.
  - Mixed-family commands are gated by subcommand:
    - `CONFIG`     → only `GET` / `RESETSTAT`
    - `CLIENT`     → only `ID`, `GETNAME`, `LIST`, `INFO`, `REPLY`, `NO-EVICT`
    - `CLUSTER`    → only `INFO`, `NODES`, `SLOTS`, `SHARDS`, `MYID`, `KEYSLOT`, `COUNTKEYSINSLOT`, `GETKEYSINSLOT`, `LINKS`, `COUNT-FAILURE-REPORTS`
    - `MEMORY`     → only `USAGE`, `STATS`, `DOCTOR`, `MALLOC-STATS`
    - `COMMAND`    → only `COUNT`, `DOCS`, `GETKEYS`, `INFO`, `LIST`
  - Outright blocked: `SUBSCRIBE`/`PSUBSCRIBE`/`SSUBSCRIBE` (blocking), `MONITOR` (stream of doom), `DEBUG` (SLEEP/SEGFAULT), `SCRIPT`/`FUNCTION`/`EVAL*`/`FCALL*` (arbitrary code).
  - `KEYS` is allowed but emits a stderr warning — prefer `SCAN` with `MATCH` on production.
- Password flows via `REDISCLI_AUTH` (env var, not argv); on bastion exec it's shell-quoted into the remote env.
- Tunnel lifecycle is idempotent, port-readiness-checked, cleaned up on SIGINT/TERM.
- Every command writes a line to `<skill>/.tmp/audit.jsonl`.

## Workflow

```bash
# One-time
cp config/.env.example .env.local
$EDITOR .env.local

# End-to-end probe
./scripts/debug_connection.sh --env-file .env.local

# One-shot (tunnel auto-starts and auto-stops; --no-auto-connect for long sessions)
./scripts/exec.sh --env-file .env.local -- PING
./scripts/exec.sh --env-file .env.local -- GET user:profile:42
./scripts/exec.sh --env-file .env.local -- HGETALL session:abc

# Redis Cluster — go via bastion, no local tunnel needed
./scripts/exec.sh --env-file .env.local --exec-mode bastion -- CLUSTER NODES

# Long-lived
./scripts/start_connection.sh --env-file .env.local
./scripts/exec.sh --env-file .env.local --no-auto-connect -- INFO replication
./scripts/stop_connection.sh --env-file .env.local
```

## Output contract (what to report back)

- cloud + exec mode (e.g. `gcp/bastion`, `aws/local`)
- topology (`single` / `cluster`)
- command invoked (verbatim)
- value summary (length, type, whether it looks sensitive — user decides masking)

## Common failure modes and what to do

- `MOVED <slot> <ip>:<port>` in `local` mode → it's a Cluster. Re-run with `--exec-mode bastion`.
- `port not open: 127.0.0.1:16379` → tunnel didn't start. Read `.tmp/tunnel_*.log`.
- `local port ... is already in use` → another tunnel is running. Stop it or pick another `REDIS_LOCAL_PORT`.
- `NOAUTH Authentication required` → fill `REDIS_PASSWORD`.
- `WRONGPASS invalid username-password pair` → fix `REDIS_USER` / `REDIS_PASSWORD`.
- `SUBSCRIBE blocked` → that's intentional. Use a dedicated terminal.
- TLS handshake error on ElastiCache → set `REDIS_TLS=1`.
- `SessionManagerPlugin is not found` → install it.
- `ExpiredToken` (AWS) → `aws sso login --profile <name>`.

## Out of scope

- Resolving business-specific key prefixes / namespaces.
- Decoding application-encoded values (msgpack/protobuf/...).
- Running `FLUSHDB`/`FLUSHALL` even with `--allow-write` — pass it through anyway? The guard lets it through with `--allow-write`, but you should still pause and double-confirm with the user.
