#!/usr/bin/env bash
# 60-secret-scan.sh — fail if a real-looking credential was committed.
# The example files must never carry real BMC passwords.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

if grep -rn --include='*.env' --include='*.yaml' \
     -E '(password|secret|token):[[:space:]]*[^<"$ ]{8,}' cluster env \
   | grep -v 'changeme' | grep -v 'REPLACE_ME'; then
  echo "possible committed credential — see matches above" >&2
  exit 1
fi
echo "no obvious committed credentials"
