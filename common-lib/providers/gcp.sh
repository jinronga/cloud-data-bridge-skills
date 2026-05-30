# shellcheck shell=bash
# GCP provider: IAP-tunneled SSH to a bastion VM, plus a "run command on the
# bastion" path for cases where a single local port can't reach the target
# (Redis Cluster, etc.). Also a Cloud SQL Auth Proxy starter for db-manager.

gcp_check_auth() {
  require_cmd gcloud
  log "active gcloud project: $(gcloud config get-value project 2>/dev/null || echo unset)"
  log "active account:        $(gcloud config get-value account 2>/dev/null || echo unset)"
}

# Start an IAP -L tunnel:  local_port -> remote_host:remote_port via bastion.
# Background process, port-ready-checked, registered with tunnel.sh.
gcp_start_iap_tunnel() {
  local local_port="$1" remote_host="$2" remote_port="$3"
  require_cmd gcloud
  require_env GCP_PROJECT
  require_env GCP_BASTION_ZONE
  require_env GCP_BASTION_NAME

  if tunnel_running; then
    log "tunnel already running, pid=$(cat "$(tunnel_pid_file)")"
    return 0
  fi
  if port_already_open; then
    die "local port $(tunnel_local_host):${local_port} is already in use by another process. Pick a different *_LOCAL_PORT or stop the other process."
  fi

  local logfile; logfile="$(tunnel_log_file)"
  : > "${logfile}"
  log "IAP SSH tunnel 127.0.0.1:${local_port} -> ${remote_host}:${remote_port} via ${GCP_BASTION_NAME}"

  gcloud compute ssh \
    --zone "${GCP_BASTION_ZONE}" \
    "${GCP_BASTION_NAME}" \
    --project "${GCP_PROJECT}" \
    --tunnel-through-iap \
    --ssh-flag="-o StrictHostKeyChecking=accept-new" \
    --ssh-flag="-o ServerAliveInterval=30" \
    -- -N -L "${local_port}:${remote_host}:${remote_port}" \
    >>"${logfile}" 2>&1 &
  local pid=$!

  tunnel_register_and_wait "${pid}" 20
}

# Start the Cloud SQL Auth Proxy listening locally on local_port.
gcp_start_cloudsql_proxy() {
  local local_port="$1" listen_host="$2" instance="$3"
  require_cmd cloud-sql-proxy
  require_env GCP_PROJECT

  if tunnel_running; then
    log "cloud-sql-proxy already running, pid=$(cat "$(tunnel_pid_file)")"
    return 0
  fi
  if port_already_open; then
    die "local port ${listen_host}:${local_port} is already in use. Pick a different DB_LOCAL_PORT."
  fi

  local logfile; logfile="$(tunnel_log_file)"
  : > "${logfile}"
  log "cloud-sql-proxy on ${listen_host}:${local_port} for ${instance}"

  cloud-sql-proxy \
    --private-ip \
    --address "${listen_host}" \
    --port "${local_port}" \
    "${instance}" \
    >>"${logfile}" 2>&1 &
  local pid=$!

  tunnel_register_and_wait "${pid}" 20
}

# Run a command on the bastion VM via IAP (no port forward needed).
# Args: <shell-quoted command string>
gcp_bastion_exec() {
  local remote_cmd="$1"
  require_cmd gcloud
  require_env GCP_PROJECT
  require_env GCP_BASTION_ZONE
  require_env GCP_BASTION_NAME

  gcloud compute ssh \
    --zone "${GCP_BASTION_ZONE}" \
    "${GCP_BASTION_NAME}" \
    --project "${GCP_PROJECT}" \
    --tunnel-through-iap \
    --ssh-flag="-o StrictHostKeyChecking=accept-new" \
    --command "${remote_cmd}"
}
