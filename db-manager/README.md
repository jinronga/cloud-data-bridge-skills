# db-manager

Run read-only SQL against a **private** managed database in GCP or AWS, without exposing it to the public internet.

- Engines: **MySQL**, **PostgreSQL**
- Clouds: **GCP** (gcloud IAP / Cloud SQL Proxy), **AWS** (SSM Session Manager port forwarding)
- Safety: read-only by default, `--allow-write` to bypass with caution

## 1. Install prerequisites

### macOS (Homebrew)

```bash
brew install mysql-client                 # for DB_ENGINE=mysql (keg-only; PATH boost is automatic in scripts)
brew install libpq                        # for DB_ENGINE=postgres (also keg-only; PATH boost is automatic)
```

### Linux (Debian/Ubuntu example)

```bash
sudo apt-get install -y mysql-client      # or default-mysql-client
sudo apt-get install -y postgresql-client
```

`nc` is not required — the scripts probe TCP via `/dev/tcp` to avoid the
`nc -z` flag-incompatibility between BSD and nmap-ncat distributions.

### If using GCP

```bash
brew install --cask google-cloud-sdk
brew install cloud-sql-proxy        # only needed for GCP_TUNNEL_MODE=cloudsql_proxy
gcloud auth login
gcloud auth application-default login
gcloud config set project <your-project>
```

### If using AWS

```bash
brew install awscli
brew install --cask session-manager-plugin
aws configure                       # or: aws sso login --profile <name>
```

Required AWS IAM (minimum):

- `ssm:StartSession`, `ssm:TerminateSession`, `ssm:DescribeSessions` on the target instance
- `ec2:DescribeInstances` for the lookup
- The target EC2 instance must have the SSM agent running and an instance profile with `AmazonSSMManagedInstanceCore`
- The target instance's security group must allow egress to the DB's port

## 2. Configure

```bash
cp config/.env.example .env.local
$EDITOR .env.local
```

Minimum fields:

| Variable | Required when |
| ---- | ---- |
| `CLOUD_PROVIDER` | always (`gcp` or `aws`) |
| `DB_ENGINE` | always (`mysql` or `postgres`) |
| `DB_USER`, `DB_PASSWORD` | always |
| `DB_REMOTE_HOST` | always (except GCP `cloudsql_proxy` mode) |
| `DB_LOCAL_PORT` | optional; default `13306` |
| `GCP_PROJECT`, `GCP_BASTION_ZONE`, `GCP_BASTION_NAME` | GCP `iap_bastion` mode |
| `GCP_CLOUDSQL_INSTANCE` | GCP `cloudsql_proxy` mode |
| `AWS_REGION`, `AWS_SSM_TARGET` | AWS |

`.env.local` (and any `.env.*`) is git-ignored by the bundled `.gitignore`.

## 3. Verify the path

```bash
./scripts/debug_connection.sh --env-file .env.local
```

Should end with `connection debug passed`. If not, the previous `==` step's output tells you what's broken.

## 4. Query

```bash
# Auto: tunnel up -> query -> tunnel down
./scripts/query.sh --env-file .env.local --sql "SELECT NOW();"

# Manual: keep the tunnel up across many queries
./scripts/start_connection.sh --env-file .env.local
./scripts/query.sh --env-file .env.local --no-auto-connect --sql "SHOW DATABASES;"
./scripts/query.sh --env-file .env.local --no-auto-connect --sql "SELECT * FROM ... LIMIT 10;"
./scripts/stop_connection.sh --env-file .env.local
```

### Read-only guard

`query.sh` rejects anything that isn't unambiguously a read. It checks:

1. The leading verb is one of `SELECT`, `SHOW`, `DESC`/`DESCRIBE`, `EXPLAIN`, `WITH`.
2. No multi-statement payload (`SELECT 1; DROP TABLE x;` is blocked).
3. No `EXPLAIN ANALYZE` / `EXPLAIN EXECUTE` (PostgreSQL **actually runs** the inner statement).
4. No writable CTE (`WITH x AS (DELETE … RETURNING) SELECT * FROM x` is blocked).
5. SQL comments (`-- …` and `/* … */`) are stripped before steps 2-4 so they can't hide writes.

Bypass for a single query (use with care — typically reserved for explicit, human-confirmed maintenance ops):

```bash
./scripts/query.sh --env-file .env.local --allow-write --sql "UPDATE ..."
```

### Audit log

Every query (read or write) writes one line to `.tmp/audit.jsonl`:

```json
{"ts":"2026-05-29T08:12:14Z","user":"alice","skill":"db-manager","cloud":"gcp",
 "action":"query","allow_write":"0","payload_sha256":"…","payload_preview":"SELECT …",
 "engine":"mysql"}
```

Tunnel start/stop events are logged too. `audit.jsonl` is git-ignored.

## 5. Troubleshooting

| Symptom | Likely cause | Fix |
| ---- | ---- | ---- |
| `port not open: 127.0.0.1:13306` | Tunnel not up | Read `.tmp/tunnel_<env>_<port>.log` for the real error |
| `local port ... is already in use` | Another tunnel / process holds the port | Stop it, or set a different `DB_LOCAL_PORT` |
| `multi-statement SQL is blocked` | `;` followed by more SQL | Split into separate `--sql` invocations |
| `EXPLAIN ANALYZE ... blocked` | PG actually runs the inner stmt | Use plain `EXPLAIN` for plan-only inspection |
| `instance does not have IP of type "PUBLIC"` | Private Cloud SQL via proxy mode | Stay on `iap_bastion`, or accept `cloud-sql-proxy --private-ip` (already set) |
| `dial tcp 10.x.x.x timeout` | Bastion/SSM target can't reach DB | Check VPC routing + DB security group ingress from the bastion |
| `SessionManagerPlugin is not found` | Plugin missing | `brew install --cask session-manager-plugin` (macOS), or [official installer](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) on Linux |
| `ExpiredToken` (AWS) | SSO session expired | `aws sso login --profile <name>` |
| `could not find default credentials` (GCP) | ADC missing | `gcloud auth application-default login` |

## 6. Security notes

- Never commit `.env.local` or any filled-in env file.
- Prefer DB accounts with read-only grants for daily work.
- Rotate DB passwords periodically; never paste them into chat logs.
- The SQL guard is a *helper*, not a moat — anyone with shell access can bypass it. Defense in depth still relies on the DB user's grants.
