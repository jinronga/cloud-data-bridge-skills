# redis-manager

Run commands against a **private** managed Redis (Memorystore / ElastiCache) without exposing it to the public internet.

- Topologies: **standalone**, **Cluster**
- Clouds: **GCP** (gcloud IAP), **AWS** (SSM Session Manager)
- Safety: read-only by default, `--allow-write` to bypass with caution

## 1. Install prerequisites

### macOS (Homebrew)

```bash
brew install redis        # only needed for REDIS_EXEC_MODE=local
```

### Linux (Debian/Ubuntu example)

```bash
sudo apt-get install -y redis-tools     # provides redis-cli
```

`nc` is not required — the scripts probe TCP via `/dev/tcp` to avoid
flag-incompatibility between BSD nc and nmap-ncat.

### If using GCP

```bash
brew install --cask google-cloud-sdk
gcloud auth login
gcloud config set project <your-project>
```

The bastion VM must have `redis-cli` installed if you plan to use `bastion` exec mode (typically `apt-get install redis-tools` on Debian/Ubuntu, `yum install redis` on RHEL).

### If using AWS

```bash
brew install awscli
brew install --cask session-manager-plugin
aws configure                       # or: aws sso login --profile <name>
```

Required AWS IAM (minimum):

- `ssm:StartSession`, `ssm:TerminateSession` on the target instance (for `local` exec / tunnel)
- For `bastion` exec mode: **`ssm:SendCommand`** and **`ssm:GetCommandInvocation`** on the target instance (this skill uses `send-command` + `AWS-RunShellScript` to safely encode the remote command rather than fragile interactive sessions)
- The SSM-managed instance needs `AmazonSSMManagedInstanceCore` in its instance profile
- The instance's security group must allow egress to the Redis port
- For `bastion` exec mode, the instance also needs `redis-cli` installed

## 2. Configure

```bash
cp config/.env.example .env.local
$EDITOR .env.local
```

Pick `REDIS_EXEC_MODE` deliberately:

- **Standalone Redis** → `local` is fine
- **Redis Cluster** → use `bastion`

Why? Cluster `MOVED`/`ASK` redirects point at the private IP of the owning shard. A single local port forward only reaches one node, so any cross-slot operation fails. Running `redis-cli` on the bastion side-steps this entirely.

## 3. Verify

```bash
./scripts/debug_connection.sh --env-file .env.local
```

Force a specific exec mode for the probe:

```bash
./scripts/debug_connection.sh --env-file .env.local --exec-mode bastion
```

## 4. Execute commands

```bash
# Auto (starts tunnel if needed for local mode)
./scripts/exec.sh --env-file .env.local -- PING
./scripts/exec.sh --env-file .env.local -- INFO replication
./scripts/exec.sh --env-file .env.local -- TTL my:key
./scripts/exec.sh --env-file .env.local -- HGETALL session:abc

# Cluster — go via bastion
./scripts/exec.sh --env-file .env.local --exec-mode bastion -- CLUSTER NODES

# Writes — explicit opt-in
./scripts/exec.sh --env-file .env.local --allow-write -- SET feature:flag enabled
```

### Read-only guard

`exec.sh` uses a **two-level allowlist**:

| Category | Allowed | Blocked |
| ---- | ---- | ---- |
| pure reads | `GET`, `MGET`, `HGETALL`, `LRANGE`, `ZRANGE`, `XRANGE`, `SCAN`, `TYPE`, `TTL`, `INFO`, `DBSIZE`, `EXISTS`, `OBJECT`, ... | `SET`, `DEL`, `EXPIRE`, `FLUSHDB`, ... |
| `CONFIG` subcommands | `GET`, `RESETSTAT` | `SET`, `REWRITE` |
| `CLIENT` subcommands | `ID`, `GETNAME`, `LIST`, `INFO`, `REPLY`, `NO-EVICT` | `KILL`, `PAUSE`, `UNPAUSE` |
| `CLUSTER` subcommands | `INFO`, `NODES`, `SLOTS`, `SHARDS`, `MYID`, `KEYSLOT`, `COUNTKEYSINSLOT`, `GETKEYSINSLOT`, `LINKS`, `COUNT-FAILURE-REPORTS` | `RESET`, `FAILOVER`, `FORGET`, `ADDSLOTS`, `MEET`, ... |
| `MEMORY` subcommands | `USAGE`, `STATS`, `DOCTOR`, `MALLOC-STATS` | `PURGE` |
| outright blocked | — | `SUBSCRIBE`/`PSUBSCRIBE`/`SSUBSCRIBE` (blocking), `MONITOR`, `DEBUG`, `SCRIPT`/`FUNCTION`/`EVAL*`/`FCALL*` |
| with warning | `KEYS` (foot-gun on large keyspaces) | — |

Bypass for a single command: `--allow-write`. Use only after explicit
human confirmation.

### Audit log

Every command (read or write) writes one line to `.tmp/audit.jsonl`:

```json
{"ts":"2026-05-29T08:12:14Z","user":"alice","skill":"redis-manager","cloud":"aws",
 "action":"exec","allow_write":"0","payload_sha256":"…","payload_preview":"HGETALL …",
 "mode":"single","exec_mode":"local"}
```

Tunnel start/stop events are logged too. `audit.jsonl` is git-ignored.

## 5. Troubleshooting

| Symptom | Likely cause | Fix |
| ---- | ---- | ---- |
| `MOVED <slot> <ip>` from `local` exec | Cluster behind a single tunnel | Switch to `--exec-mode bastion` |
| `port not open: 127.0.0.1:16379` | Tunnel didn't start | Read `.tmp/tunnel_<env>_<port>.log` |
| `local port ... is already in use` | Another tunnel / process holds the port | Stop it, or set a different `REDIS_LOCAL_PORT` |
| `NOAUTH Authentication required` | Auth needed but not set | Fill `REDIS_PASSWORD` |
| `WRONGPASS invalid username-password pair` | ACL user mismatch | Check `REDIS_USER` / `REDIS_PASSWORD` |
| `SUBSCRIBE / MONITOR blocked` | Guard refuses blocking commands | Intentional — run those from your own terminal |
| `redis-cli: command not found` (local) | No local client | `brew install redis` (macOS) / `apt install redis-tools` (Debian) |
| `redis-cli: command not found` (bastion exec) | Client missing on bastion | Install `redis-tools` / `redis` on the bastion |
| `ssm command status: Failed` | Bastion command non-zero exit | Re-run with verbose output by SSHing manually |
| `SessionManagerPlugin is not found` | AWS plugin missing | `brew install --cask session-manager-plugin` |
| `ExpiredToken` (AWS) | SSO expired | `aws sso login --profile <name>` |
| TLS handshake failure | ElastiCache encryption-in-transit | Set `REDIS_TLS=1` |

## 6. Security notes

- Never commit `.env.local`.
- Prefer ACL users scoped to read-only command categories (`+@read`) for daily inspection.
- The command guard is a *helper*, not a moat — final defense lives in the ACL grants.
- Avoid `KEYS *` on large datasets; prefer `SCAN` with a sensible `MATCH` pattern.
