#!/usr/bin/env bash
set -uo pipefail

TEST_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON_LIB="$(cd -P "${TEST_DIR}/.." && pwd)"

export SKILL_NAME="providers-test"
export SKILL_DIR="$(mktemp -d)"
export ENV_FILE_RESOLVED="${SKILL_DIR}/test.local"
export PATH="${SKILL_DIR}/bin:${PATH}"
mkdir -p "${SKILL_DIR}/.tmp" "${SKILL_DIR}/bin"
trap "rm -rf '${SKILL_DIR}'" EXIT

tunnel_local_host() { echo "127.0.0.1"; }
tunnel_local_port() { echo "${TEST_LOCAL_PORT:-19002}"; }

# shellcheck disable=SC1091
source "${COMMON_LIB}/core.sh"
# shellcheck disable=SC1091
source "${COMMON_LIB}/tunnel.sh"
# shellcheck disable=SC1091
source "${COMMON_LIB}/providers/aws.sh"
# shellcheck disable=SC1091
source "${COMMON_LIB}/providers/gcp.sh"

cat >"${SKILL_DIR}/bin/aws" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_AWS_LOG}"
case "$*" in
  *"sts get-caller-identity"*) printf '{"Account":"123456789012"}\n' ;;
  *"ssm start-session"*) sleep 60 ;;
  *"ssm send-command"*) printf 'cmd-123\n' ;;
  *"ssm wait command-executed"*) exit 0 ;;
  *"ssm get-command-invocation"*"Status"*) printf 'Success\n' ;;
  *"ssm get-command-invocation"*"StandardOutputContent"*) printf 'PONG\n' ;;
  *"ssm get-command-invocation"*"StandardErrorContent"*) printf 'None\n' ;;
esac
EOF

cat >"${SKILL_DIR}/bin/gcloud" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_GCLOUD_LOG}"
case "$*" in
  *"config get-value project"*) printf 'test-project\n' ;;
  *"config get-value account"*) printf 'tester@example.com\n' ;;
  *"compute ssh"*) sleep 60 ;;
esac
EOF

cat >"${SKILL_DIR}/bin/cloud-sql-proxy" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_CLOUDSQL_LOG}"
sleep 60
EOF

cat >"${SKILL_DIR}/bin/session-manager-plugin" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

chmod +x "${SKILL_DIR}/bin/aws" "${SKILL_DIR}/bin/gcloud" "${SKILL_DIR}/bin/cloud-sql-proxy" "${SKILL_DIR}/bin/session-manager-plugin"

export FAKE_AWS_LOG="${SKILL_DIR}/aws.log"
export FAKE_GCLOUD_LOG="${SKILL_DIR}/gcloud.log"
export FAKE_CLOUDSQL_LOG="${SKILL_DIR}/cloudsql.log"

PASSED=0
FAILED=0

pass() { echo "  ok-pass : $*"; PASSED=$((PASSED + 1)); }
fail() { echo "  FAIL    : $*"; FAILED=$((FAILED + 1)); }

assert_contains() {
  local file="$1" needle="$2" label="$3"
  local i=0
  while (( i < 20 )); do
    if grep -F -- "${needle}" "${file}" >/dev/null 2>&1; then
      pass "${label}"
      return 0
    fi
    sleep 0.05
    i=$((i + 1))
  done
  fail "${label} missing '${needle}' in ${file}"
}

tunnel_register_and_wait() {
  local pid="$1"
  echo "${pid}" >"$(tunnel_pid_file)"
}

port_already_open() { return 1; }

echo "== provider command assembly =="

export AWS_REGION="us-east-1"
export AWS_PROFILE="prod"
export AWS_SSM_TARGET="i-0123456789abcdef0"
aws_start_ssm_remote_tunnel "13306" "db.internal" "3306"
assert_contains "${FAKE_AWS_LOG}" "ssm start-session" "aws remote tunnel invokes start-session"
assert_contains "${FAKE_AWS_LOG}" "--document-name AWS-StartPortForwardingSessionToRemoteHost" "aws remote tunnel uses remote-host document"
assert_contains "${FAKE_AWS_LOG}" "--parameters host=db.internal,portNumber=3306,localPortNumber=13306" "aws remote tunnel passes host and ports"
pid="$(cat "$(tunnel_pid_file)")"
stop_tunnel >/dev/null 2>/dev/null
wait "${pid}" 2>/dev/null || true

: >"${FAKE_AWS_LOG}"
aws_start_ssm_local_tunnel "15432" "5432"
assert_contains "${FAKE_AWS_LOG}" "--document-name AWS-StartPortForwardingSession" "aws local tunnel uses local document"
assert_contains "${FAKE_AWS_LOG}" "--parameters portNumber=5432,localPortNumber=15432" "aws local tunnel passes ports"
pid="$(cat "$(tunnel_pid_file)")"
stop_tunnel >/dev/null 2>/dev/null
wait "${pid}" 2>/dev/null || true

export GCP_PROJECT="project-a"
export GCP_BASTION_ZONE="us-central1-a"
export GCP_BASTION_NAME="bastion-a"
gcp_start_iap_tunnel "16379" "redis.internal" "6379"
assert_contains "${FAKE_GCLOUD_LOG}" "compute ssh" "gcp iap tunnel invokes compute ssh"
assert_contains "${FAKE_GCLOUD_LOG}" "--tunnel-through-iap" "gcp iap tunnel enables IAP"
assert_contains "${FAKE_GCLOUD_LOG}" "-L 16379:redis.internal:6379" "gcp iap tunnel passes local forward"
pid="$(cat "$(tunnel_pid_file)")"
stop_tunnel >/dev/null 2>/dev/null
wait "${pid}" 2>/dev/null || true

export GCP_CLOUDSQL_INSTANCE="project-a:us-central1:db-a"
gcp_start_cloudsql_proxy "15432" "127.0.0.1" "${GCP_CLOUDSQL_INSTANCE}"
assert_contains "${FAKE_CLOUDSQL_LOG}" "--private-ip" "cloud sql proxy uses private ip"
assert_contains "${FAKE_CLOUDSQL_LOG}" "--port 15432" "cloud sql proxy passes port"
assert_contains "${FAKE_CLOUDSQL_LOG}" "project-a:us-central1:db-a" "cloud sql proxy passes instance"
pid="$(cat "$(tunnel_pid_file)")"
stop_tunnel >/dev/null 2>/dev/null
wait "${pid}" 2>/dev/null || true

echo "----"
echo "passed=${PASSED} failed=${FAILED}"
exit "${FAILED}"
