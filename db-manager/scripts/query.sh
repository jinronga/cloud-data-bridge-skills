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
SQL=""
AUTO_CONNECT="1"
ALLOW_WRITE="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file)        ENV_FILE="$2"; shift 2 ;;
    --sql)             SQL="$2"; shift 2 ;;
    --no-auto-connect) AUTO_CONNECT="0"; shift 1 ;;
    --allow-write)     ALLOW_WRITE="1"; shift 1 ;;
    -h|--help)
      cat <<EOF
Usage: $0 [--env-file <path>] [--no-auto-connect] [--allow-write] --sql "<sql>"

By default only read-only SQL is allowed:
  SELECT / SHOW / DESC[RIBE] / EXPLAIN (without ANALYZE) / WITH (read-only CTE)

Additionally blocked:
  - multi-statement payloads ("...; DROP TABLE x;")
  - EXPLAIN ANALYZE / EXPLAIN EXECUTE (executes the inner statement on PG)
  - WITH containing INSERT/UPDATE/DELETE/MERGE (writable CTE on PG)

Use --allow-write to bypass — only after explicit human confirmation.
EOF
      exit 0
      ;;
    *) die "unknown arg: $1 (try --help)" ;;
  esac
done

[[ -z "${SQL}" ]] && die "--sql is required"

load_env "${ENV_FILE}"
load_provider_lib

if [[ "${ALLOW_WRITE}" != "1" ]]; then
  ensure_readonly_sql "${SQL}"
fi

TUNNEL_STARTED_BY_ME=0
if [[ "${AUTO_CONNECT}" == "1" ]] && ! tunnel_running; then
  db_start_tunnel
  TUNNEL_STARTED_BY_ME=1
fi
install_tunnel_trap

audit_log "query" "${ALLOW_WRITE}" "${SQL}" "\"engine\":\"$(db_engine)\""
run_db_query "${SQL}"
