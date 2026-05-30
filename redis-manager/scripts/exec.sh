#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_DIR="$(cd -P "${SCRIPT_DIR}/.." && pwd)"
COMMON_LIB="$(cd -P "${SKILL_DIR}/.." && pwd)/common-lib"
SKILL_NAME="redis-manager"

# shellcheck disable=SC1091
source "${COMMON_LIB}/init.sh"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/engine.sh"

ENV_FILE=""
ALLOW_WRITE="0"
AUTO_CONNECT="1"
EXEC_MODE_OVERRIDE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file)        ENV_FILE="$2"; shift 2 ;;
    --allow-write)     ALLOW_WRITE="1"; shift 1 ;;
    --no-auto-connect) AUTO_CONNECT="0"; shift 1 ;;
    --exec-mode)       EXEC_MODE_OVERRIDE="$2"; shift 2 ;;   # local | bastion
    -h|--help)
      cat <<EOF
Usage: $0 [--env-file <path>] [--exec-mode local|bastion] [--allow-write] [--no-auto-connect] -- <REDIS_COMMAND...>

Exec modes:
  local   (default) — via the local tunnel started by start_connection.sh
  bastion           — run redis-cli on the bastion / SSM instance.
                      Required for Redis Cluster (MOVED redirects reference
                      private IPs not reachable through a single forwarded port).

Read-only is enforced by default:
  - Pure read commands (GET/MGET/HGETALL/...) are allowed.
  - CONFIG/CLIENT/CLUSTER/MEMORY/COMMAND are gated by an explicit
    read-only subcommand allowlist (e.g. CONFIG GET is OK, CONFIG SET is not).
  - SUBSCRIBE/PSUBSCRIBE/MONITOR/DEBUG/SCRIPT/EVAL are blocked outright.
  - KEYS is allowed with a stderr warning.

Use --allow-write only after explicit human confirmation in chat.

Examples:
  $0 --env-file .env.local -- PING
  $0 --env-file .env.local -- GET user:profile:42
  $0 --env-file .env.local -- HGETALL session:abc123
  $0 --env-file .env.local --exec-mode bastion -- CLUSTER NODES
EOF
      exit 0
      ;;
    --) shift 1; break ;;
    *) die "unknown arg: $1 (try --help)" ;;
  esac
done

[[ $# -lt 1 ]] && die "missing redis command. Example: -- GET foo"

CMD_ARGS=("$@")
ensure_readonly_redis_cmd "${ALLOW_WRITE}" "${CMD_ARGS[0]}" "${CMD_ARGS[1]:-}"

load_env "${ENV_FILE}"
load_provider_lib

EXEC_MODE="${EXEC_MODE_OVERRIDE:-$(redis_exec_mode)}"

audit_log "exec" "${ALLOW_WRITE}" "${CMD_ARGS[*]}" \
  "\"mode\":\"$(redis_mode)\",\"exec_mode\":\"${EXEC_MODE}\""

if [[ "${EXEC_MODE}" == "bastion" ]]; then
  run_redis_cli_on_bastion "${CMD_ARGS[@]}"
  exit 0
fi

# Local exec — needs the tunnel up.
TUNNEL_STARTED_BY_ME=0
if [[ "${AUTO_CONNECT}" == "1" ]] && ! tunnel_running; then
  redis_start_tunnel
  TUNNEL_STARTED_BY_ME=1
fi
install_tunnel_trap

run_redis_cli "${CMD_ARGS[@]}"
