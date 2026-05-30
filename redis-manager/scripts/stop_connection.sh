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
while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file) ENV_FILE="$2"; shift 2 ;;
    -h|--help) echo "Usage: $0 [--env-file <path>]"; exit 0 ;;
    *) die "unknown arg: $1" ;;
  esac
done

load_env "${ENV_FILE}"
stop_tunnel
audit_log "tunnel-stop" "0" "$(tunnel_local_port)"
