#!/usr/bin/env bash
# 50-verify.sh — one-shot health report for the lab.
# Read-only. Run this before and after every change.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
[ -f "${REPO_ROOT}/env/variables.env" ] && source "${REPO_ROOT}/env/variables.env"

NAMESPACE="${NAMESPACE:-metal3}"
CLUSTER_NAME="${CLUSTER_NAME:-lab-01}"

hr() { printf '%s\n' "------------------------------------------------------------"; }

hr; echo "management cluster: $(kubectl config current-context 2>/dev/null || echo unknown)"
kubectl get nodes 2>/dev/null | sed 's/^/  /'

hr; echo "controllers (should be Running):"
for ns in cert-manager capi-system capi-kubeadm-bootstrap-system capi-kubeadm-control-plane-system capm3-system baremetal-operator-system; do
  printf '  %-36s ' "${ns}"
  kubectl get pods -n "${ns}" --no-headers 2>/dev/null \
    | awk '{print $3}' | sort -u | tr '\n' ' ' || true
  echo
done

hr; echo "cluster objects:"
kubectl -n "${NAMESPACE}" get cluster,machine,kubeadmcontrolplane 2>/dev/null | sed 's/^/  /'

hr; echo "bare-metal hosts:"
kubectl -n "${NAMESPACE}" get bmh 2>/dev/null | sed 's/^/  /'

hr; echo "hosts not 'provisioned' or 'available' (worth a look):"
kubectl -n "${NAMESPACE}" get bmh -o json 2>/dev/null \
  | jq -r '.items[] | select(.status.provisioning.state != "provisioned" and .status.provisioning.state != "available")
           | "  \(.metadata.name): \(.status.provisioning.state) \(.status.errorMessage // "")"' || true

hr; echo "machines without a provisioned host:"
kubectl -n "${NAMESPACE}" get metal3machine -o json 2>/dev/null \
  | jq -r '.items[] | select((.spec.providerID // "") == "")
           | "  \(.metadata.name): no host assigned (check hostSelector)"' || true

hr; echo "workload nodes (if kubeconfig exists):"
if [ -f "${REPO_ROOT}/rendered/${CLUSTER_NAME}.kubeconfig" ]; then
  kubectl --kubeconfig "${REPO_ROOT}/rendered/${CLUSTER_NAME}.kubeconfig" get nodes 2>/dev/null | sed 's/^/  /'
else
  echo "  rendered/${CLUSTER_NAME}.kubeconfig not found"
fi

hr
echo "Full detail: ./scripts/50-verify.sh | less -R"
