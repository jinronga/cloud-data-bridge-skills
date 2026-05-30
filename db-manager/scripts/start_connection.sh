#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_DIR="$(cd -P "${SCRIPT_DIR}/.." && pwd)"
COMMON_LIB="$(cd -P "${SKILL_DIR}/.." && pwd)/common-lib"
SKILL_NAME="db-manager"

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

Starts a local tunnel to your private database, dispatched by CLOUD_PROVIDER:
  CLOUD_PROVIDER=gcp  -> gcloud IAP through bastion, or cloud-sql-proxy
  CLOUD_PROVIDER=aws  -> aws ssm start-session port forwarding
EOF
      exit 0
      ;;
    *) die "unknown arg: $1 (try --help)" ;;
  esac
done

load_env "${ENV_FILE}"
load_provider_lib
db_start_tunnel

audit_log "tunnel-start" "0" "$(cloud_provider)/${GCP_TUNNEL_MODE:-${AWS_TUNNEL_MODE:-default}}" \
  "\"engine\":\"$(db_engine)\",\"local_port\":\"$(tunnel_local_port)\""
