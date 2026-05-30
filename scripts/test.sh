#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

echo "== bash syntax =="
find common-lib db-manager redis-manager -name '*.sh' -print0 | xargs -0 -n1 bash -n

echo "== shellcheck =="
if command -v shellcheck >/dev/null 2>&1; then
  # Default to error-level findings so CI catches correctness issues without
  # making existing style warnings a migration blocker. Tighten locally with:
  #   SHELLCHECK_FLAGS="-S warning" ./scripts/test.sh
  shellcheck_flags="${SHELLCHECK_FLAGS:--S error}"
  # shellcheck disable=SC2086
  find common-lib db-manager redis-manager scripts -name '*.sh' -print0 | xargs -0 shellcheck ${shellcheck_flags}
else
  echo "shellcheck not found; skipping. Install shellcheck locally or rely on CI."
fi

echo "== unit tests =="
bash common-lib/tests/guards_test.sh
bash common-lib/tests/tunnel_test.sh
bash common-lib/tests/providers_test.sh

echo "== all checks passed =="
