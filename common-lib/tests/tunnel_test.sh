#!/usr/bin/env bash
set -uo pipefail

TEST_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON_LIB="$(cd -P "${TEST_DIR}/.." && pwd)"

export SKILL_NAME="tunnel-test"
export SKILL_DIR="$(mktemp -d)"
export ENV_FILE_RESOLVED="${SKILL_DIR}/prod.local"
mkdir -p "${SKILL_DIR}/.tmp"
trap "rm -rf '${SKILL_DIR}'" EXIT

tunnel_local_host() { echo "127.0.0.1"; }
tunnel_local_port() { echo "${TEST_LOCAL_PORT:-19001}"; }

# shellcheck disable=SC1091
source "${COMMON_LIB}/core.sh"
# shellcheck disable=SC1091
source "${COMMON_LIB}/tunnel.sh"

PASSED=0
FAILED=0

pass() { echo "  ok-pass : $*"; PASSED=$((PASSED + 1)); }
fail() { echo "  FAIL    : $*"; FAILED=$((FAILED + 1)); }

assert_eq() {
  local expected="$1" actual="$2" label="$3"
  if [[ "${expected}" == "${actual}" ]]; then
    pass "${label}"
  else
    fail "${label} expected='${expected}' actual='${actual}'"
  fi
}

assert_file() {
  local path="$1" label="$2"
  if [[ -f "${path}" ]]; then
    pass "${label}"
  else
    fail "${label} missing ${path}"
  fi
}

assert_not_file() {
  local path="$1" label="$2"
  if [[ ! -f "${path}" ]]; then
    pass "${label}"
  else
    fail "${label} still exists ${path}"
  fi
}

echo "== tunnel lifecycle =="
assert_eq "${SKILL_DIR}/.tmp/tunnel_prod_19001.pid" "$(tunnel_pid_file)" "pid path is env-and-port scoped"
assert_eq "${SKILL_DIR}/.tmp/tunnel_prod_19001.log" "$(tunnel_log_file)" "log path is env-and-port scoped"

sleep 60 &
pid=$!
echo "${pid}" >"$(tunnel_pid_file)"

if tunnel_running; then
  pass "tunnel_running detects live pid"
else
  fail "tunnel_running should detect live pid"
fi

stop_tunnel >/dev/null 2>/dev/null
wait "${pid}" 2>/dev/null || true
assert_not_file "$(tunnel_pid_file)" "stop_tunnel removes pid file"

if kill -0 "${pid}" 2>/dev/null; then
  fail "stop_tunnel should terminate pid ${pid}"
  kill "${pid}" 2>/dev/null || true
else
  pass "stop_tunnel terminates pid"
fi

echo "999999" >"$(tunnel_pid_file)"
stop_tunnel >/dev/null 2>/dev/null
assert_not_file "$(tunnel_pid_file)" "stop_tunnel cleans stale pid file"

wait_for_port() { return 0; }
sleep 60 &
pid=$!
tunnel_register_and_wait "${pid}" 1 >/dev/null
assert_file "$(tunnel_pid_file)" "tunnel_register_and_wait writes pid file"
assert_eq "${pid}" "$(cat "$(tunnel_pid_file)")" "tunnel_register_and_wait records pid"
stop_tunnel >/dev/null 2>/dev/null
wait "${pid}" 2>/dev/null || true

echo "----"
echo "passed=${PASSED} failed=${FAILED}"
exit "${FAILED}"
