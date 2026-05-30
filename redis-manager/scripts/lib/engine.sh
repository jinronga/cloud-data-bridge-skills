# shellcheck shell=bash
# redis-manager engine: redis-cli adapter (local & bastion modes).
# Sourced after common-lib/init.sh.

# ---- topology -------------------------------------------------------------
redis_mode() { echo "${REDIS_MODE:-single}"; }    # single | cluster

# ---- tunnel-side hooks (used by common-lib/tunnel.sh) --------------------
tunnel_local_host() { echo "${REDIS_LOCAL_HOST:-127.0.0.1}"; }
tunnel_local_port() { echo "${REDIS_LOCAL_PORT:-16379}"; }
remote_redis_port() { echo "${REDIS_REMOTE_PORT:-6379}"; }

# ---- exec mode ------------------------------------------------------------
# local   — talk to the local tunnel
# bastion — run redis-cli on the SSM/IAP target (required for Redis Cluster)
redis_exec_mode() { echo "${REDIS_EXEC_MODE:-local}"; }

# ---- redis-cli argv builder -----------------------------------------------
# Echoes a quoted argv string suitable for both local exec and remote `sh -c`.
_redis_cli_args() {
  local host="$1" port="$2"
  shift 2
  local args=(-h "${host}" -p "${port}" --no-raw)
  [[ "$(redis_mode)" == "cluster" ]] && args+=(-c)
  [[ -n "${REDIS_USER:-}" ]]         && args+=(--user "${REDIS_USER}")
  [[ -n "${REDIS_DB:-}" ]]           && args+=(-n "${REDIS_DB}")
  [[ "${REDIS_TLS:-0}" == "1" ]]     && args+=(--tls)
  args+=("$@")
  # Quote each arg safely.
  local out=""
  local a
  for a in "${args[@]}"; do
    out+="$(printf '%q ' "${a}")"
  done
  printf '%s' "${out% }"
}

# ---- local exec -----------------------------------------------------------
run_redis_cli() {
  require_cmd redis-cli
  local host port
  host="$(tunnel_local_host)"
  port="$(tunnel_local_port)"

  local args=(-h "${host}" -p "${port}" --no-raw)
  [[ "$(redis_mode)" == "cluster" ]] && args+=(-c)
  [[ -n "${REDIS_USER:-}" ]]         && args+=(--user "${REDIS_USER}")
  [[ -n "${REDIS_DB:-}" ]]           && args+=(-n "${REDIS_DB}")
  [[ "${REDIS_TLS:-0}" == "1" ]]     && args+=(--tls)

  if [[ -n "${REDIS_PASSWORD:-}" ]]; then
    REDISCLI_AUTH="${REDIS_PASSWORD}" redis-cli "${args[@]}" "$@"
  else
    redis-cli "${args[@]}" "$@"
  fi
}

# ---- bastion exec ---------------------------------------------------------
# Build the remote command, pass it to the provider's bastion-exec helper.
run_redis_cli_on_bastion() {
  require_env REDIS_REMOTE_HOST
  local rport; rport="$(remote_redis_port)"
  local argline; argline="$(_redis_cli_args "${REDIS_REMOTE_HOST}" "${rport}" "$@")"

  local remote_cmd="redis-cli ${argline}"
  if [[ -n "${REDIS_PASSWORD:-}" ]]; then
    # printf %q quotes for the remote shell.
    local q; q="$(printf '%q' "${REDIS_PASSWORD}")"
    remote_cmd="REDISCLI_AUTH=${q} ${remote_cmd}"
  fi

  case "$(cloud_provider)" in
    gcp) gcp_bastion_exec "${remote_cmd}" ;;
    aws) aws_bastion_exec "${remote_cmd}" ;;
  esac
}

# ---- provider dispatch wrappers ------------------------------------------
redis_start_tunnel() {
  require_env REDIS_REMOTE_HOST
  local lport rport
  lport="$(tunnel_local_port)"
  rport="$(remote_redis_port)"
  case "$(cloud_provider)" in
    gcp) gcp_start_iap_tunnel "${lport}" "${REDIS_REMOTE_HOST}" "${rport}" ;;
    aws) aws_start_ssm_remote_tunnel "${lport}" "${REDIS_REMOTE_HOST}" "${rport}" ;;
  esac
}

redis_check_auth() {
  case "$(cloud_provider)" in
    gcp) gcp_check_auth ;;
    aws) aws_check_auth ;;
  esac
}
