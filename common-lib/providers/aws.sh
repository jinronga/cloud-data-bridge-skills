# shellcheck shell=bash
# AWS provider: SSM Session Manager port forwarding, plus a send-command-based
# "run on bastion" path (Redis Cluster, etc.). NOT the previous interactive
# AWS-StartInteractiveCommand approach — that document doesn't exist publicly;
# send-command + AWS-RunShellScript is the supported path.

aws_check_auth() {
  require_cmd aws
  local profile_arg=()
  [[ -n "${AWS_PROFILE:-}" ]] && profile_arg+=(--profile "${AWS_PROFILE}")
  log "active AWS identity:"
  aws sts get-caller-identity \
    --region "${AWS_REGION:-us-east-1}" \
    "${profile_arg[@]:+${profile_arg[@]}}" \
    || die "aws sts get-caller-identity failed. Run 'aws configure' or 'aws sso login'."
}

# Forward local_port -> remote_host:remote_port through an SSM-managed instance.
aws_start_ssm_remote_tunnel() {
  local local_port="$1" remote_host="$2" remote_port="$3"
  require_cmd aws
  require_cmd session-manager-plugin
  require_env AWS_REGION
  require_env AWS_SSM_TARGET

  if tunnel_running; then
    log "tunnel already running, pid=$(cat "$(tunnel_pid_file)")"
    return 0
  fi
  if port_already_open; then
    die "local port $(tunnel_local_host):${local_port} is already in use. Pick a different *_LOCAL_PORT or stop the other process."
  fi

  local profile_arg=()
  [[ -n "${AWS_PROFILE:-}" ]] && profile_arg+=(--profile "${AWS_PROFILE}")

  local logfile; logfile="$(tunnel_log_file)"
  : > "${logfile}"
  log "SSM port-forward 127.0.0.1:${local_port} -> ${remote_host}:${remote_port} via ${AWS_SSM_TARGET}"

  aws ssm start-session \
    --region "${AWS_REGION}" \
    "${profile_arg[@]:+${profile_arg[@]}}" \
    --target "${AWS_SSM_TARGET}" \
    --document-name AWS-StartPortForwardingSessionToRemoteHost \
    --parameters "host=${remote_host},portNumber=${remote_port},localPortNumber=${local_port}" \
    >>"${logfile}" 2>&1 &
  local pid=$!

  tunnel_register_and_wait "${pid}" 25
}

# Forward local_port -> port on the SSM target itself.
aws_start_ssm_local_tunnel() {
  local local_port="$1" remote_port="$2"
  require_cmd aws
  require_cmd session-manager-plugin
  require_env AWS_REGION
  require_env AWS_SSM_TARGET

  if tunnel_running; then
    log "tunnel already running, pid=$(cat "$(tunnel_pid_file)")"
    return 0
  fi
  if port_already_open; then
    die "local port $(tunnel_local_host):${local_port} is already in use. Pick a different *_LOCAL_PORT or stop the other process."
  fi

  local profile_arg=()
  [[ -n "${AWS_PROFILE:-}" ]] && profile_arg+=(--profile "${AWS_PROFILE}")

  local logfile; logfile="$(tunnel_log_file)"
  : > "${logfile}"
  log "SSM port-forward 127.0.0.1:${local_port} -> ${AWS_SSM_TARGET}:${remote_port}"

  aws ssm start-session \
    --region "${AWS_REGION}" \
    "${profile_arg[@]:+${profile_arg[@]}}" \
    --target "${AWS_SSM_TARGET}" \
    --document-name AWS-StartPortForwardingSession \
    --parameters "portNumber=${remote_port},localPortNumber=${local_port}" \
    >>"${logfile}" 2>&1 &
  local pid=$!

  tunnel_register_and_wait "${pid}" 25
}

# Run a shell command on the SSM target via send-command (no tunnel needed).
# Output goes to stdout (and stderr on Failed). Args: <remote_cmd_string>.
aws_bastion_exec() {
  local remote_cmd="$1"
  require_cmd aws
  require_env AWS_REGION
  require_env AWS_SSM_TARGET

  local profile_arg=()
  [[ -n "${AWS_PROFILE:-}" ]] && profile_arg+=(--profile "${AWS_PROFILE}")

  # Safely encode the command as a JSON string array. Python3 is on every
  # modern macOS / Linux; jq is the fallback. The previous hand-rolled
  # `\"...${cmd//\"/\\\"}...\"` approach was fragile against $ ` and \.
  local cmd_param
  if command -v python3 >/dev/null 2>&1; then
    cmd_param="commands=$(printf '%s' "${remote_cmd}" \
      | python3 -c 'import json,sys; print(json.dumps([sys.stdin.read()]))')"
  elif command -v jq >/dev/null 2>&1; then
    cmd_param="commands=[$(printf '%s' "${remote_cmd}" | jq -Rsa .)]"
  else
    die "need python3 or jq on PATH to safely encode the SSM command payload"
  fi

  local cmd_id
  cmd_id="$(aws ssm send-command \
    --region "${AWS_REGION}" \
    "${profile_arg[@]:+${profile_arg[@]}}" \
    --document-name AWS-RunShellScript \
    --instance-ids "${AWS_SSM_TARGET}" \
    --parameters "${cmd_param}" \
    --comment "cloud-data-bridge ${SKILL_NAME}" \
    --query 'Command.CommandId' --output text 2>&1)" \
    || die "ssm send-command failed: ${cmd_id}"

  log "ssm send-command id=${cmd_id} — waiting for completion"

  # Poll. Use `aws ssm wait command-executed` if available, fall back to manual.
  if aws ssm wait command-executed \
      --region "${AWS_REGION}" \
      "${profile_arg[@]:+${profile_arg[@]}}" \
      --command-id "${cmd_id}" \
      --instance-id "${AWS_SSM_TARGET}" 2>/dev/null; then
    :
  else
    # Manual fallback — `wait` errors if status ends Failed/TimedOut/Cancelled.
    :
  fi

  local status stdout stderr_out
  status="$(aws ssm get-command-invocation \
    --region "${AWS_REGION}" \
    "${profile_arg[@]:+${profile_arg[@]}}" \
    --command-id "${cmd_id}" \
    --instance-id "${AWS_SSM_TARGET}" \
    --query 'Status' --output text)"

  stdout="$(aws ssm get-command-invocation \
    --region "${AWS_REGION}" \
    "${profile_arg[@]:+${profile_arg[@]}}" \
    --command-id "${cmd_id}" \
    --instance-id "${AWS_SSM_TARGET}" \
    --query 'StandardOutputContent' --output text)"

  stderr_out="$(aws ssm get-command-invocation \
    --region "${AWS_REGION}" \
    "${profile_arg[@]:+${profile_arg[@]}}" \
    --command-id "${cmd_id}" \
    --instance-id "${AWS_SSM_TARGET}" \
    --query 'StandardErrorContent' --output text)"

  [[ -n "${stdout}" && "${stdout}" != "None" ]] && printf '%s\n' "${stdout}"
  [[ -n "${stderr_out}" && "${stderr_out}" != "None" ]] && printf '%s\n' "${stderr_out}" >&2

  [[ "${status}" == "Success" ]] || die "ssm command status: ${status}"
}
