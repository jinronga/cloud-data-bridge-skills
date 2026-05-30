# shellcheck shell=bash
# db-manager engine: mysql / postgres adapter + tunnel-local-port resolution.
# Sourced after common-lib/init.sh.

# ---- engine selection -----------------------------------------------------
db_engine() {
  local v="${DB_ENGINE:-mysql}"
  case "${v}" in
    mysql|postgres|postgresql) echo "${v}" ;;
    *) die "unsupported DB_ENGINE: ${v} (expected mysql|postgres)" ;;
  esac
}

default_remote_port() {
  case "$(db_engine)" in
    mysql) echo 3306 ;;
    postgres|postgresql) echo 5432 ;;
  esac
}

# ---- tunnel-side hooks (used by common-lib/tunnel.sh) ---------------------
tunnel_local_host() { echo "${DB_LOCAL_HOST:-127.0.0.1}"; }
tunnel_local_port() { echo "${DB_LOCAL_PORT:-13306}"; }
remote_db_port()    { echo "${DB_REMOTE_PORT:-$(default_remote_port)}"; }

# ---- PATH boost for macOS Homebrew (no-op on Linux) ----------------------
if [[ "$(uname -s)" == "Darwin" ]]; then
  export PATH="/opt/homebrew/opt/mysql-client/bin:/usr/local/opt/mysql-client/bin:/opt/homebrew/opt/libpq/bin:/usr/local/opt/libpq/bin:${PATH}"
fi

# ---- query execution ------------------------------------------------------
# Uses --defaults-extra-file / .pgpass so the password never appears on argv
# (env-var leak via /proc/PID/environ is harder to avoid but at least it's
# not visible in `ps`).
run_db_query() {
  local sql="$1"
  local host port user pass name
  host="$(tunnel_local_host)"
  port="$(tunnel_local_port)"
  user="${DB_USER:?DB_USER required}"
  pass="${DB_PASSWORD:?DB_PASSWORD required}"
  name="${DB_NAME:-}"

  case "$(db_engine)" in
    mysql)
      require_cmd mysql
      local cnf; cnf="$(mktemp)"
      chmod 600 "${cnf}"
      # shellcheck disable=SC2064
      trap "rm -f '${cnf}'" RETURN
      cat >"${cnf}" <<EOF
[client]
host=${host}
port=${port}
user=${user}
password="${pass//\"/\\\"}"
protocol=TCP
EOF
      if [[ -n "${name}" ]]; then
        mysql --defaults-extra-file="${cnf}" -D "${name}" -e "${sql}"
      else
        mysql --defaults-extra-file="${cnf}" -e "${sql}"
      fi
      ;;
    postgres|postgresql)
      require_cmd psql
      # libpq reads ~/.pgpass; build a temp one with restrictive mode.
      local pgpass; pgpass="$(mktemp)"
      chmod 600 "${pgpass}"
      printf '%s:%s:%s:%s:%s\n' "${host}" "${port}" "${name:-*}" "${user}" "${pass}" >"${pgpass}"
      # shellcheck disable=SC2064
      trap "rm -f '${pgpass}'" RETURN
      PGPASSFILE="${pgpass}" psql \
        -h "${host}" -p "${port}" -U "${user}" \
        ${name:+-d "${name}"} \
        -v ON_ERROR_STOP=1 \
        -c "${sql}"
      ;;
  esac
}

# ---- provider dispatch wrappers ------------------------------------------
db_start_tunnel() {
  case "$(cloud_provider)" in
    gcp)
      case "${GCP_TUNNEL_MODE:-iap_bastion}" in
        iap_bastion)
          require_env DB_REMOTE_HOST
          gcp_start_iap_tunnel "$(tunnel_local_port)" "${DB_REMOTE_HOST}" "$(remote_db_port)"
          ;;
        cloudsql_proxy)
          require_env GCP_CLOUDSQL_INSTANCE
          gcp_start_cloudsql_proxy "$(tunnel_local_port)" "$(tunnel_local_host)" "${GCP_CLOUDSQL_INSTANCE}"
          ;;
        *) die "unsupported GCP_TUNNEL_MODE: ${GCP_TUNNEL_MODE}" ;;
      esac
      ;;
    aws)
      case "${AWS_TUNNEL_MODE:-ssm_remote_host}" in
        ssm_remote_host)
          require_env DB_REMOTE_HOST
          aws_start_ssm_remote_tunnel "$(tunnel_local_port)" "${DB_REMOTE_HOST}" "$(remote_db_port)"
          ;;
        ssm_local)
          aws_start_ssm_local_tunnel "$(tunnel_local_port)" "$(remote_db_port)"
          ;;
        *) die "unsupported AWS_TUNNEL_MODE: ${AWS_TUNNEL_MODE}" ;;
      esac
      ;;
  esac
}

db_check_auth() {
  case "$(cloud_provider)" in
    gcp) gcp_check_auth ;;
    aws) aws_check_auth ;;
  esac
}
