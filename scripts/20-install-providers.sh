#!/usr/bin/env bash
# 20-install-providers.sh — cert-manager -> BMO -> CAPI core -> CAPM3.
#
# Order is load-bearing and is NOT the order most people assume:
#   clusterctl init --infrastructure metal3 installs CAPM3 ONLY.
#   It does not install the BareMetalHost CRD. Without BMO installed first,
#   CAPM3 crash-loops on "no matches for kind BareMetalHost".
#
# Ironic is not handled here — see docs/03-metal3-install.md.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
[ -f "${REPO_ROOT}/env/variables.env" ] && source "${REPO_ROOT}/env/variables.env"
# shellcheck source=scripts/lib/versions.sh
source "${REPO_ROOT}/scripts/lib/versions.sh"
load_versions "${REPO_ROOT}"

CAPM3_VERSION="${CAPM3_VERSION:-v1.14.4}"
CAPI_VERSION="${CAPI_VERSION:-v1.14.5}"
CERT_MANAGER_VERSION="${CERT_MANAGER_VERSION:-v1.22.0}"
BMO_VERSION="${BMO_VERSION:-v0.14.4}"
IPAM_VERSION="${IPAM_VERSION:-v1.14.4}"

echo "== 1/4 cert-manager ${CERT_MANAGER_VERSION} =="
kubectl apply -f "https://github.com/cert-manager/cert-manager/releases/download/${CERT_MANAGER_VERSION}/cert-manager.yaml"
kubectl wait --for=condition=Available -n cert-manager deploy --all --timeout=300s

echo "== 2/4 Bare Metal Operator ${BMO_VERSION} (installs the BareMetalHost CRD) =="
kubectl apply -f "https://github.com/metal3-io/baremetal-operator/releases/download/${BMO_VERSION}/baremetal-operator.yaml"
kubectl wait --for=condition=Available -n baremetal-operator-system deploy --all --timeout=300s

if ! kubectl api-resources 2>/dev/null | grep -q '^baremetalhosts'; then
  echo "FATAL: BareMetalHost CRD still missing after BMO install."
  exit 1
fi
echo "BareMetalHost CRD present."

echo "== 3/4 CAPI core + kubeadm providers (${CAPI_VERSION}) =="
clusterctl init \
  --core "cluster-api:${CAPI_VERSION}" \
  --bootstrap "kubeadm:${CAPI_VERSION}" \
  --control-plane "kubeadm:${CAPI_VERSION}"

echo "== 4/4 Metal3 infrastructure provider (CAPM3 ${CAPM3_VERSION}) =="
clusterctl init --infrastructure "metal3:${CAPM3_VERSION}" --ipam "ipam:${IPAM_VERSION}"

echo
echo "== waiting for controllers =="
for ns in capm3-system baremetal-operator-system; do
  kubectl wait --for=condition=Available deploy --all -n "${ns}" --timeout=300s || true
done

echo
echo "== verifying CAPM3 sees BareMetalHost (the real 'installed' signal) =="
if kubectl -n capm3-system logs deploy/capm3-controller-manager --tail=200 2>/dev/null \
     | grep -q 'no matches for kind "BareMetalHost"'; then
  echo "CAPM3 started before the CRD existed — restarting it."
  kubectl -n capm3-system rollout restart deploy/capm3-controller-manager
  kubectl -n capm3-system rollout status deploy/capm3-controller-manager --timeout=180s
fi

kubectl get pods -n capm3-system
kubectl get pods -n baremetal-operator-system
echo
echo "Reminder: Ironic is NOT installed by this script. See docs/03-metal3-install.md."
echo "Next: ./scripts/30-register-hosts.sh"
