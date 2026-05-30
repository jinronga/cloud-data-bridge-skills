# shellcheck shell=bash
# Single source-point for cloud-data-bridge skills. Entry scripts:
#
#   SKILL_NAME="db-manager"
#   SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
#   SKILL_DIR="$(cd -P "${SCRIPT_DIR}/.." && pwd)"
#   COMMON_LIB="$(cd -P "${SKILL_DIR}/.." && pwd)/common-lib"
#   source "${COMMON_LIB}/init.sh"
#
# After this returns, callers should `source "${SCRIPT_DIR}/lib/engine.sh"`
# (which defines tunnel_local_host / tunnel_local_port / run_* helpers).

: "${COMMON_LIB:?COMMON_LIB must be set before sourcing init.sh}"

# shellcheck disable=SC1091
source "${COMMON_LIB}/core.sh"
# shellcheck disable=SC1091
source "${COMMON_LIB}/tunnel.sh"
# shellcheck disable=SC1091
source "${COMMON_LIB}/audit.sh"
# shellcheck disable=SC1091
source "${COMMON_LIB}/guards.sh"
