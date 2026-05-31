# shellcheck shell=bash
# Shared core helpers for cloud-data-bridge skills.
# Source from init.sh — do not execute directly.
#
# Expected pre-set vars (from the calling entry script):
#   SKILL_NAME   — "db-manager" / "redis-manager"
#   SKILL_DIR    — absolute path to the skill root (the dir holding scripts/ and config/)

: "${SKILL_NAME:?SKILL_NAME must be set before sourcing core.sh}"
: "${SKILL_DIR:?SKILL_DIR must be set before sourcing core.sh}"

TMP_DIR="${SKILL_DIR}/.tmp"
mkdir -p "${TMP_DIR}"

log() { echo "[${SKILL_NAME}] $*"; }
err() { echo "[${SKILL_NAME}] $*" >&2; }
die() { err "$@"; exit 1; }

# ---- env loading ----------------------------------------------------------

load_env() {
  local env_file="${1:-}"
  [[ -z "${env_file}" ]] && env_file="${SKILL_DIR}/.env.local"
  if [[ ! -f "${env_file}" ]]; then
    err "env file not found: ${env_file}"
    err "copy the example first: cp config/.env.example .env.local"
    exit 1
  fi
  # Remember which env file produced the current process — used by tunnel.sh
  # to derive a unique PID/log path so two concurrent envs don't clash.
  ENV_FILE_RESOLVED="$(cd -P "$(dirname "${env_file}")" && pwd)/$(basename "${env_file}")"
  export ENV_FILE_RESOLVED
  # shellcheck disable=SC1090
  source "${env_file}"
}

# ---- preconditions --------------------------------------------------------

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command missing: $1"
}

require_env() {
  local name="$1"
  [[ -z "${!name:-}" ]] && die "required env missing in $(basename "${ENV_FILE_RESOLVED:-.env.local}"): ${name}"
}

# ---- cloud provider dispatch ---------------------------------------------

cloud_provider() {
  local v="${CLOUD_PROVIDER:-}"
  [[ -z "${v}" ]] && die "CLOUD_PROVIDER is required (gcp|aws)"
  case "${v}" in
    gcp|aws) echo "${v}" ;;
    *) die "unsupported CLOUD_PROVIDER: ${v} (expected gcp|aws)" ;;
  esac
}

# Path to common-lib, regardless of whether this skill was invoked through a
# symlink in ~/.claude/skills/. `cd -P` resolves through the symlink so
# `${SKILL_DIR}/../common-lib` lands in the real repo.
common_lib_dir() {
  echo "$(cd -P "${SKILL_DIR}/.." && pwd)/common-lib"
}

load_provider_lib() {
  local cl
  cl="$(common_lib_dir)"
  case "$(cloud_provider)" in
    gcp)
      # shellcheck disable=SC1091
      source "${cl}/providers/gcp.sh"
      ;;
    aws)
      # shellcheck disable=SC1091
      source "${cl}/providers/aws.sh"
      ;;
  esac
}

# ---- JSON escape (used by audit.sh) --------------------------------------

json_escape() {
  local s="$1"
  if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$s" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))'
  elif command -v jq >/dev/null 2>&1; then
    printf '%s' "$s" | jq -Rsa .
  else
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '"%s"' "$s"
  fi
}

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$1" | sha256sum | awk '{print $1}'
  else
    echo "no-hash"
  fi
}
