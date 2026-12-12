#!/usr/bin/env bash
# 45-apply-clusterclass.sh — render cluster/fleet/clusterclass.yaml with env values,
# validate it against the live CRDs, then apply.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "${REPO_ROOT}/env/variables.env"

OUT="${REPO_ROOT}/rendered/clusterclass.yaml"
mkdir -p "${REPO_ROOT}/rendered"

command -v envsubst >/dev/null 2>&1 || { echo "envsubst not found (gettext package)"; exit 1; }

envsubst < "${REPO_ROOT}/cluster/fleet/clusterclass.yaml" > "${OUT}"
echo "Rendered: ${OUT}"

echo "== server-side dry run (CRD validation) =="
if kubectl apply --dry-run=server -f "${OUT}" >/dev/null 2>&1; then
  echo "  ok"
else
  echo "  FAILED — details:"
  kubectl apply --dry-run=server -f "${OUT}" || true
  exit 1
fi

echo
read -r -p "Apply ClusterClass to the management cluster? [y/N] " reply
case "${reply}" in
  y|Y) kubectl apply -f "${OUT}" ;;
  *)   echo "Not applied. Rendered file left at ${OUT}." ;;
esac
