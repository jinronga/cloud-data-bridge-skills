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
    -h|--help)
      cat <<EOF
Usage: $0 [--env-file <path>]

Starts a local tunnel to your private Redis, dispatched by CLOUD_PROVIDER.
NOTE: For Redis Cluster, prefer --exec-mode bastion on exec.sh rather than
the local tunnel — MOVED redirects refer to private IPs that won't be
reachable through a single forwarded port.
EOF
      exit 0
      ;;
    *) die "unknown arg: $1 (try --help)" ;;
  esac
done

load_env "${ENV_FILE}"
load_provider_lib
redis_start_tunnel

audit_log "tunnel-start" "0" "$(cloud_provider)" \
  "\"mode\":\"$(redis_mode)\",\"local_port\":\"$(tunnel_local_port)\""
