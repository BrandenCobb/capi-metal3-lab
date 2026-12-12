#!/usr/bin/env bash
# 10-create-kind-mgmt.sh — create the disposable management cluster.
# Idempotent: re-running is a no-op if the cluster already exists.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
[ -f "${REPO_ROOT}/env/variables.env" ] && source "${REPO_ROOT}/env/variables.env"

KIND_CLUSTER_NAME="${KIND_CLUSTER_NAME:-capi-mgmt}"
KIND_HTTP_HOSTPORT="${KIND_HTTP_HOSTPORT:-30080}"

if kind get clusters 2>/dev/null | grep -qx "${KIND_CLUSTER_NAME}"; then
  echo "kind cluster '${KIND_CLUSTER_NAME}' already exists — skipping create."
else
  echo "Creating kind cluster '${KIND_CLUSTER_NAME}'..."
  kind create cluster --name "${KIND_CLUSTER_NAME}" --config - <<EOF
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
    extraPortMappings:
      # hosts (or emulated BMCs) must be able to reach Ironic + the image server
      - containerPort: 30080
        hostPort: ${KIND_HTTP_HOSTPORT}
        protocol: TCP
  - role: worker
EOF
fi

kubectl config use-context "kind-${KIND_CLUSTER_NAME}" >/dev/null
echo
echo "Context: $(kubectl config current-context)"
kubectl get nodes
echo
echo "Next: ./scripts/20-install-providers.sh"
