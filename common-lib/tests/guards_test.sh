#!/usr/bin/env bash
# Unit tests for the SQL and Redis read-only guards.
#
# Run:   bash common-lib/tests/guards_test.sh
# Exits non-zero if any assertion fails. No external deps.

set -uo pipefail

TEST_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON_LIB="$(cd -P "${TEST_DIR}/.." && pwd)"

export SKILL_NAME="guards-test"
export SKILL_DIR="$(mktemp -d)"
mkdir -p "${SKILL_DIR}/.tmp"
trap "rm -rf '${SKILL_DIR}'" EXIT

# shellcheck disable=SC1091
source "${COMMON_LIB}/core.sh"
# shellcheck disable=SC1091
source "${COMMON_LIB}/guards.sh"

PASSED=0; FAILED=0

# Subshell wrapping is required so that `die` (which calls `exit 1`) doesn't
# tear down the test harness.
sql_ok()    { if ( ensure_readonly_sql "$1" ) >/dev/null 2>&1; then echo "  ok-pass : $1"; PASSED=$((PASSED+1));
              else echo "  FAIL    (expected pass): $1"; FAILED=$((FAILED+1)); fi; }
sql_block() { if ( ensure_readonly_sql "$1" ) >/dev/null 2>&1; then echo "  FAIL    (expected block): $1"; FAILED=$((FAILED+1));
              else echo "  ok-block: $1"; PASSED=$((PASSED+1)); fi; }

cmd_ok()    { if ( ensure_readonly_redis_cmd "$@" ) >/dev/null 2>&1; then echo "  ok-pass : $*"; PASSED=$((PASSED+1));
              else echo "  FAIL    (expected pass): $*"; FAILED=$((FAILED+1)); fi; }
cmd_block() { if ( ensure_readonly_redis_cmd "$@" ) >/dev/null 2>&1; then echo "  FAIL    (expected block): $*"; FAILED=$((FAILED+1));
              else echo "  ok-block: $*"; PASSED=$((PASSED+1)); fi; }

echo "== SQL guard =="
# Allowed shapes
sql_ok    "SELECT 1"
sql_ok    "  select * from users limit 10  "
sql_ok    "SHOW TABLES"
sql_ok    "DESCRIBE users"
sql_ok    "DESC users"
sql_ok    "WITH x AS (SELECT 1) SELECT * FROM x"
sql_ok    "EXPLAIN SELECT * FROM users"
# Blocked: write verbs
sql_block "DELETE FROM users"
sql_block "DROP TABLE users"
sql_block "INSERT INTO users VALUES (1)"
sql_block "UPDATE users SET x = 1"
# Blocked: multi-statement
sql_block "SELECT 1; DROP TABLE x"
sql_block "SELECT 1; SELECT 2"
# Blocked: comment-hidden writes
sql_block "/* trick */ DELETE FROM users"
sql_block $'-- comment\nDELETE FROM users'
# Blocked: EXPLAIN ANALYZE/EXECUTE (PG side-effects)
sql_block "EXPLAIN ANALYZE DELETE FROM users"
sql_block "EXPLAIN EXECUTE foo"
# Blocked: writable CTE
sql_block "WITH t AS (DELETE FROM users RETURNING *) SELECT * FROM t"
sql_block "WITH t AS (UPDATE users SET x=1 RETURNING *) SELECT * FROM t"
sql_block "WITH t AS (INSERT INTO users VALUES (1) RETURNING *) SELECT * FROM t"

echo "== Redis guard =="
# Pure reads
cmd_ok    0 GET key
cmd_ok    0 MGET k1 k2
cmd_ok    0 HGETALL hash
cmd_ok    0 SCAN 0
cmd_ok    0 INFO
cmd_ok    0 TTL key
# Subcommand-gated families: allowed subcommands
cmd_ok    0 CONFIG GET maxmemory
cmd_ok    0 CLUSTER NODES
cmd_ok    0 CLUSTER INFO
cmd_ok    0 MEMORY USAGE key
cmd_ok    0 CLIENT LIST
# Subcommand-gated families: blocked subcommands
cmd_block 0 CONFIG SET maxmemory 1gb
cmd_block 0 CONFIG REWRITE
cmd_block 0 CLIENT KILL ID 42
cmd_block 0 CLUSTER RESET
cmd_block 0 CLUSTER FAILOVER
cmd_block 0 CLUSTER FORGET node-id
cmd_block 0 MEMORY PURGE
# Outright blocked (crash / hang / arbitrary code)
cmd_block 0 DEBUG SLEEP 5
cmd_block 0 DEBUG SEGFAULT
cmd_block 0 MONITOR
cmd_block 0 SUBSCRIBE channel
cmd_block 0 PSUBSCRIBE "*"
cmd_block 0 EVAL "return 1" 0
cmd_block 0 EVALSHA aabb 0
cmd_block 0 SCRIPT FLUSH
cmd_block 0 FUNCTION DELETE foo
# Bare writes
cmd_block 0 SET foo bar
cmd_block 0 DEL foo
cmd_block 0 FLUSHDB
cmd_block 0 FLUSHALL
# Unknown command — deny by default
cmd_block 0 NOTACOMMAND
# --allow-write bypass
cmd_ok    1 SET foo bar
cmd_ok    1 FLUSHDB
cmd_ok    1 CONFIG SET maxmemory 1gb

echo "----"
echo "passed=${PASSED} failed=${FAILED}"
exit "${FAILED}"
