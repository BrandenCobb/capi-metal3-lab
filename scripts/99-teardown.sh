#!/usr/bin/env bash
# 99-teardown.sh — delete the lab. Asks twice for the destructive path.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
[ -f "${REPO_ROOT}/env/variables.env" ] && source "${REPO_ROOT}/env/variables.env"

KIND_CLUSTER_NAME="${KIND_CLUSTER_NAME:-capi-mgmt}"
NAMESPACE="${NAMESPACE:-metal3}"
CLUSTER_NAME="${CLUSTER_NAME:-lab-01}"

echo "This will delete:"
echo "  - workload cluster '${CLUSTER_NAME}' in namespace '${NAMESPACE}' (if present)"
echo "  - kind management cluster '${KIND_CLUSTER_NAME}'"
echo
echo "It will NOT touch physical hardware state beyond deprovisioning hosts"
echo "that belong to the deleted cluster."
echo
read -r -p "Type the kind cluster name to confirm: " reply
if [ "${reply}" != "${KIND_CLUSTER_NAME}" ]; then
  echo "Aborted."
  exit 1
fi

if kubectl config get-contexts "kind-${KIND_CLUSTER_NAME}" >/dev/null 2>&1; then
  kubectl config use-context "kind-${KIND_CLUSTER_NAME}" >/dev/null
  if kubectl -n "${NAMESPACE}" get cluster "${CLUSTER_NAME}" >/dev/null 2>&1; then
    echo "Deleting workload cluster ${CLUSTER_NAME} (this deprovisions hosts)..."
    kubectl -n "${NAMESPACE}" delete cluster "${CLUSTER_NAME}" --timeout=10m || true
  fi
fi

echo "Deleting kind cluster ${KIND_CLUSTER_NAME}..."
kind delete cluster --name "${KIND_CLUSTER_NAME}" || true

echo "Done. Hosts may need a manual power cycle if they were mid-provision."
