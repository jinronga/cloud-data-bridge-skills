# shellcheck shell=bash
# Append-only audit log for both read and write operations.
# Each line is a self-contained JSON object → easy to grep / ship to ELK / etc.
#
# Schema:
#   ts             ISO-8601 UTC
#   user           $USER
#   skill          db-manager | redis-manager
#   cloud          gcp | aws
#   action         e.g. "query" | "exec" | "tunnel-start" | "tunnel-stop"
#   allow_write    "0" | "1"
#   payload_sha256 sha256 of full payload (SQL text, Redis args, ...)
#   payload_preview first 120 chars
#   extra          caller-supplied JSON fragment (no leading comma)

audit_log() {
  local action="$1"
  local allow_write="${2:-0}"
  local payload="${3:-}"
  local extra="${4:-}"   # already-formatted JSON keys, e.g. '"engine":"mysql"'

  local audit_file="${SKILL_DIR}/.tmp/audit.jsonl"
  local ts user cloud sha preview
  ts="$(date -u +%FT%TZ)"
  user="${USER:-unknown}"
  cloud="${CLOUD_PROVIDER:-unknown}"
  sha="$(sha256_of "${payload}")"
  preview="${payload:0:120}"
  preview="$(json_escape "${preview}")"  # produces a quoted string

  local line
  line=$(printf '{"ts":"%s","user":%s,"skill":"%s","cloud":"%s","action":"%s","allow_write":"%s","payload_sha256":"%s","payload_preview":%s' \
    "${ts}" "$(json_escape "${user}")" "${SKILL_NAME}" "${cloud}" "${action}" "${allow_write}" "${sha}" "${preview}")
  [[ -n "${extra}" ]] && line="${line},${extra}"
  line="${line}}"

  printf '%s\n' "${line}" >> "${audit_file}"
}
