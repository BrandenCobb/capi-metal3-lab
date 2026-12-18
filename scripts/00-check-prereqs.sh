#!/usr/bin/env bash
# 00-check-prereqs.sh — verify the local toolchain and provider availability.
# Read-only. Safe to run anywhere.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
[ -f "${REPO_ROOT}/env/variables.env" ] && source "${REPO_ROOT}/env/variables.env"
# shellcheck source=scripts/lib/versions.sh
source "${REPO_ROOT}/scripts/lib/versions.sh"
load_versions "${REPO_ROOT}"

CAPM3_VERSION="${CAPM3_VERSION:-v1.14.4}"
CAPI_VERSION="${CAPI_VERSION:-v1.14.5}"

fail=0
ok()   { printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad()  { printf '  \033[31mMISS\033[0m %s\n' "$1"; fail=1; }
warn() { printf '  \033[33mwarn\033[0m %s\n' "$1"; }

echo "== toolchain =="
for bin in docker kind kubectl clusterctl yq jq; do
  if command -v "${bin}" >/dev/null 2>&1; then ok "${bin}"; else bad "${bin} (required)"; fi
done
for bin in kubeconform yamllint shellcheck; do
  if command -v "${bin}" >/dev/null 2>&1; then ok "${bin}"; else warn "${bin} (optional: validation only)"; fi
done

echo "== docker daemon =="
if docker info >/dev/null 2>&1; then ok "docker daemon reachable"; else bad "docker daemon not reachable"; fi

echo "== clusterctl =="
if clusterctl version >/dev/null 2>&1; then
  ok "$(clusterctl version -o short 2>/dev/null || clusterctl version | head -1)"
else
  bad "clusterctl not functional"
fi

echo "== provider availability (CAPI ${CAPI_VERSION}, CAPM3 ${CAPM3_VERSION}) =="
if clusterctl generate provider --infrastructure "metal3:${CAPM3_VERSION}" >/dev/null 2>&1; then
  ok "metal3 ${CAPM3_VERSION} resolvable from provider registry"
else
  bad "cannot resolve metal3:${CAPM3_VERSION} — upgrade clusterctl or check network"
fi

echo "== variables =="
if [ -f "${REPO_ROOT}/env/variables.env" ]; then
  ok "env/variables.env present"
else
  warn "env/variables.env missing (cp env/variables.example.env env/variables.env)"
fi

echo
if [ "${fail}" -ne 0 ]; then
  echo "FAILED — fix the MISS lines above before continuing."
  exit 1
fi
echo "All required checks passed."
