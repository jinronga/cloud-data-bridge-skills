# shellcheck shell=bash
# Read-only guards for SQL and Redis. Belt-and-suspenders helpers, not the
# only line of defense — the DB user's / Redis ACL's grants are.

# ---- SQL guard ------------------------------------------------------------
#
# Blocks anything that isn't unambiguously a read:
#   1. allowlist of leading verbs: SELECT / SHOW / DESC[RIBE] / EXPLAIN / WITH
#   2. PG-style writable CTEs: WITH ... ( INSERT|UPDATE|DELETE|MERGE )
#   3. EXPLAIN ANALYZE / EXPLAIN EXECUTE (PG runs the inner statement)
#   4. multi-statement payloads (`SELECT 1; DROP TABLE x;`)
#
# Comment-stripping is done first so `-- DROP TABLE x` doesn't fool the
# multi-statement check, and `/* ; */ DELETE` doesn't sneak past.

ensure_readonly_sql() {
  local sql="$1"

  # Strip /* ... */ block comments (non-greedy-ish) and -- line comments.
  local stripped
  stripped="$(printf '%s' "${sql}" \
    | perl -0pe 's{/\*.*?\*/}{}gs; s{--[^\n]*}{}g' 2>/dev/null \
    || printf '%s' "${sql}")"

  # Collapse whitespace.
  stripped="$(printf '%s' "${stripped}" | tr '\n\t' '  ' | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//')"

  # Detect multi-statement: any `;` not at the very end.
  local trimmed="${stripped%;}"
  if [[ "${trimmed}" == *";"* ]]; then
    die "multi-statement SQL is blocked. Run one statement at a time. Offender: '${stripped:0:80}'"
  fi

  local upper
  upper="$(printf '%s' "${stripped}" | tr '[:lower:]' '[:upper:]')"

  if [[ ! "${upper}" =~ ^(SELECT|SHOW|DESCRIBE|DESC|EXPLAIN|WITH)([[:space:]]|\() ]]; then
    die "only read-only SQL allowed (SELECT/SHOW/DESC[RIBE]/EXPLAIN/WITH). Got: '${stripped:0:80}'"
  fi

  if [[ "${upper}" =~ ^EXPLAIN[[:space:]]+(ANALYZE|EXECUTE) ]]; then
    die "EXPLAIN ANALYZE / EXPLAIN EXECUTE actually run the inner statement on PostgreSQL — blocked. Use plain EXPLAIN for plan-only inspection."
  fi

  if [[ "${upper}" =~ ^WITH[[:space:]] ]]; then
    if [[ "${upper}" =~ \([[:space:]]*(INSERT|UPDATE|DELETE|MERGE)[[:space:]] ]]; then
      die "WITH clause containing a writable CTE (INSERT/UPDATE/DELETE/MERGE) is blocked."
    fi
  fi
}

# ---- Redis guard ----------------------------------------------------------
#
# Two-level allowlist:
#   - Single-token reads (GET, LRANGE, ...) always allowed.
#   - Command families with mixed read/write subcommands (CONFIG, CLIENT,
#     CLUSTER, MEMORY, COMMAND) gated by an explicit subcommand allowlist.
#   - DEBUG / MONITOR / *SUBSCRIBE are blocked outright (crash / hang risk).
#   - KEYS is allowed with a stderr warning (full-keyspace scan is a foot-gun).
#
# Usage: ensure_readonly_redis_cmd <allow_write_flag> <cmd> [<sub>]
#                                  ^ "1" disables the guard entirely.

ensure_readonly_redis_cmd() {
  local allow_write="${1:-0}"
  local cmd="${2:-}"
  local sub="${3:-}"

  if [[ "${allow_write}" == "1" ]]; then
    return 0
  fi

  [[ -z "${cmd}" ]] && die "no redis command provided"

  local UCMD USUB
  UCMD="$(printf '%s' "${cmd}" | tr '[:lower:]' '[:upper:]')"
  USUB="$(printf '%s' "${sub}" | tr '[:lower:]' '[:upper:]')"

  case "${UCMD}" in
    PING|ECHO|INFO|DBSIZE|TIME|HELLO|LOLWUT|WAIT|LATENCY|\
    TYPE|EXISTS|TTL|PTTL|RANDOMKEY|OBJECT|DUMP|SCAN|\
    GET|MGET|GETRANGE|STRLEN|GETBIT|BITCOUNT|BITPOS|\
    HGET|HMGET|HGETALL|HEXISTS|HKEYS|HVALS|HLEN|HSCAN|HSTRLEN|HRANDFIELD|\
    LLEN|LRANGE|LINDEX|LPOS|\
    SMEMBERS|SISMEMBER|SMISMEMBER|SCARD|SDIFF|SINTER|SUNION|SSCAN|SRANDMEMBER|SINTERCARD|\
    ZRANGE|ZRANGEBYSCORE|ZRANGEBYLEX|ZREVRANGE|ZREVRANGEBYSCORE|ZREVRANGEBYLEX|\
    ZCARD|ZCOUNT|ZSCORE|ZMSCORE|ZRANK|ZREVRANK|ZSCAN|ZLEXCOUNT|ZRANDMEMBER|ZDIFF|ZINTER|ZUNION|ZINTERCARD|\
    XLEN|XRANGE|XREVRANGE|XREAD|XINFO|XPENDING|\
    PFCOUNT|\
    GEODIST|GEOHASH|GEOPOS|GEORADIUS_RO|GEORADIUSBYMEMBER_RO|GEOSEARCH|\
    PUBSUB|ACL)
      return 0
      ;;

    KEYS)
      err "warning: KEYS scans the entire keyspace and may block the server. Prefer SCAN with MATCH on production."
      return 0
      ;;

    CONFIG)
      case "${USUB}" in
        GET|RESETSTAT) return 0 ;;
        *) die "CONFIG ${USUB:-(no subcommand)} is blocked (write/admin). Allowed: GET, RESETSTAT." ;;
      esac
      ;;
    CLIENT)
      case "${USUB}" in
        ID|GETNAME|LIST|INFO|REPLY|NO-EVICT) return 0 ;;
        *) die "CLIENT ${USUB:-(no subcommand)} is blocked. Allowed: ID, GETNAME, LIST, INFO." ;;
      esac
      ;;
    CLUSTER)
      case "${USUB}" in
        INFO|NODES|SLOTS|SHARDS|MYID|KEYSLOT|COUNTKEYSINSLOT|GETKEYSINSLOT|COUNT-FAILURE-REPORTS|LINKS) return 0 ;;
        *) die "CLUSTER ${USUB:-(no subcommand)} is blocked (write/admin). Allowed: INFO, NODES, SLOTS, SHARDS, MYID, KEYSLOT, COUNTKEYSINSLOT, GETKEYSINSLOT, LINKS, COUNT-FAILURE-REPORTS." ;;
      esac
      ;;
    MEMORY)
      case "${USUB}" in
        USAGE|STATS|DOCTOR|MALLOC-STATS) return 0 ;;
        *) die "MEMORY ${USUB:-(no subcommand)} is blocked. Allowed: USAGE, STATS, DOCTOR, MALLOC-STATS." ;;
      esac
      ;;
    COMMAND)
      case "${USUB}" in
        ''|COUNT|DOCS|GETKEYS|INFO|LIST) return 0 ;;
        *) die "COMMAND ${USUB} is blocked." ;;
      esac
      ;;

    SUBSCRIBE|PSUBSCRIBE|SSUBSCRIBE|UNSUBSCRIBE|PUNSUBSCRIBE|SUNSUBSCRIBE)
      die "${UCMD} puts redis-cli into a blocking pub/sub state; use it from your own terminal, not the skill."
      ;;
    DEBUG)
      die "DEBUG ${USUB:-} is blocked (DEBUG SEGFAULT / SLEEP can crash or freeze the instance)."
      ;;
    MONITOR)
      die "MONITOR floods stdout and noticeably degrades the server; blocked."
      ;;
    SCRIPT|FUNCTION|EVAL|EVALSHA|EVAL_RO|EVALSHA_RO|FCALL|FCALL_RO)
      die "${UCMD} can execute arbitrary code; not on the read-only allowlist."
      ;;

    *)
      die "command '${UCMD}' is not on the read-only allowlist. Pass --allow-write only after explicit human confirmation."
      ;;
  esac
}
