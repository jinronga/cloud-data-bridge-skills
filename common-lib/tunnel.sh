# shellcheck shell=bash
# Tunnel lifecycle: PID/log file naming, readiness probe, stop with process-group cleanup.
#
# Each skill must define BEFORE sourcing this file:
#   tunnel_local_host  — function echoing the local listen host (e.g. 127.0.0.1)
#   tunnel_local_port  — function echoing the local listen port (e.g. 13306)

# Per-env, per-port PID/log files — so two .env files don't clash on the same skill.
_tunnel_slot() {
  local lport envname
  lport="$(tunnel_local_port)"
  envname="$(basename "${ENV_FILE_RESOLVED:-default}" .local)"
  envname="${envname//[^a-zA-Z0-9_-]/_}"
  echo "${envname}_${lport}"
}

tunnel_pid_file() { echo "${TMP_DIR}/tunnel_$(_tunnel_slot).pid"; }
tunnel_log_file() { echo "${TMP_DIR}/tunnel_$(_tunnel_slot).log"; }

tunnel_running() {
  local pidfile pid
  pidfile="$(tunnel_pid_file)"
  [[ -f "${pidfile}" ]] || return 1
  pid="$(cat "${pidfile}" 2>/dev/null || true)"
  [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null
}

probe_port() {
  local host port
  host="$(tunnel_local_host)"
  port="$(tunnel_local_port)"
  # /dev/tcp avoids netcat-flavor differences across distros.
  (exec 9<>"/dev/tcp/${host}/${port}") >/dev/null 2>&1
}

# Wait up to N seconds for the local port to accept a TCP connection.
wait_for_port() {
  local timeout="${1:-20}" i=0
  while (( i < timeout * 2 )); do
    probe_port && return 0
    sleep 0.5
    ((i++))
  done
  return 1
}

# Check whether the chosen local port is already taken by something else.
port_already_open() {
  probe_port
}

stop_tunnel() {
  local pidfile pid
  pidfile="$(tunnel_pid_file)"
  if [[ ! -f "${pidfile}" ]]; then
    log "no tunnel pid file, nothing to stop"
    return 0
  fi
  pid="$(cat "${pidfile}" 2>/dev/null || true)"
  if [[ -z "${pid}" ]]; then
    rm -f "${pidfile}"
    log "empty pid file, cleaned up"
    return 0
  fi

  if kill -0 "${pid}" 2>/dev/null; then
    # Kill children first (SSM/gcloud spawn helper procs that don't die with parent).
    pkill -TERM -P "${pid}" 2>/dev/null || true
    kill -TERM "${pid}" 2>/dev/null || true
    # Grace, then escalate.
    local i=0
    while (( i < 10 )) && kill -0 "${pid}" 2>/dev/null; do
      sleep 0.2; ((i++))
    done
    if kill -0 "${pid}" 2>/dev/null; then
      pkill -KILL -P "${pid}" 2>/dev/null || true
      kill -KILL "${pid}" 2>/dev/null || true
    fi
    log "tunnel ${pid} stopped"
  else
    log "process ${pid} not running, cleaning up pid file"
  fi
  rm -f "${pidfile}"
}

# Generic tunnel-start finisher: every provider calls this after backgrounding
# its tunnel process so behaviour (readiness, log tail on failure) is uniform.
tunnel_register_and_wait() {
  local pid="$1" timeout="${2:-20}"
  local pidfile logfile
  pidfile="$(tunnel_pid_file)"
  logfile="$(tunnel_log_file)"
  echo "${pid}" > "${pidfile}"

  if wait_for_port "${timeout}"; then
    log "tunnel ready, pid=${pid}, log=${logfile}"
    return 0
  fi

  err "tunnel failed: port $(tunnel_local_host):$(tunnel_local_port) not reachable within ${timeout}s"
  if [[ -f "${logfile}" ]]; then
    err "--- tail of ${logfile} ---"
    tail -n 30 "${logfile}" >&2 || true
    err "--- end ---"
  fi
  stop_tunnel
  exit 1
}

# Install a uniform signal trap that auto-stops the tunnel on Ctrl+C / TERM
# IF this script was the one that started it. Entry scripts set the flag
# `TUNNEL_STARTED_BY_ME=1` after start, and call `install_tunnel_trap` once.
install_tunnel_trap() {
  trap '_tunnel_trap_cleanup' EXIT INT TERM
}

_tunnel_trap_cleanup() {
  local code=$?
  if [[ "${TUNNEL_STARTED_BY_ME:-0}" == "1" ]]; then
    stop_tunnel >/dev/null 2>&1 || true
  fi
  exit "${code}"
}
