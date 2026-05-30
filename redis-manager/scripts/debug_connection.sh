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
EXEC_MODE_OVERRIDE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file)  ENV_FILE="$2"; shift 2 ;;
    --exec-mode) EXEC_MODE_OVERRIDE="$2"; shift 2 ;;
    -h|--help) echo "Usage: $0 [--env-file <path>] [--exec-mode local|bastion]"; exit 0 ;;
    *) die "unknown arg: $1" ;;
  esac
done

load_env "${ENV_FILE}"
load_provider_lib

EXEC_MODE="${EXEC_MODE_OVERRIDE:-$(redis_exec_mode)}"

echo "== Step 1: provider & mode =="
echo "CLOUD_PROVIDER=$(cloud_provider)"
echo "REDIS_MODE=$(redis_mode)"
echo "REDIS_EXEC_MODE=${EXEC_MODE}"
echo "tunnel slot: $(tunnel_pid_file)"

echo "== Step 2: cloud CLI auth =="
redis_check_auth

if [[ "${EXEC_MODE}" == "bastion" ]]; then
  echo "== Step 3: bastion exec PING =="
  run_redis_cli_on_bastion PING
else
  echo "== Step 3: ensure tunnel =="
  if tunnel_running; then
    log "tunnel already running, pid=$(cat "$(tunnel_pid_file)")"
  else
    redis_start_tunnel
  fi

  echo "== Step 4: TCP probe on $(tunnel_local_host):$(tunnel_local_port) =="
  if probe_port; then
    log "port open"
  else
    die "port not open: $(tunnel_local_host):$(tunnel_local_port) — check $(tunnel_log_file)"
  fi

  echo "== Step 5: redis-cli PING =="
  run_redis_cli PING
fi

log "connection debug passed"
