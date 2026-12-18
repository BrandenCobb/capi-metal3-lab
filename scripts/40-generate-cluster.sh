#!/usr/bin/env bash
# 40-generate-cluster.sh — render (never apply) the workload cluster manifests.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "${REPO_ROOT}/env/variables.env"
# shellcheck source=scripts/lib/versions.sh
source "${REPO_ROOT}/scripts/lib/versions.sh"
load_versions "${REPO_ROOT}"

CAPM3_VERSION="${CAPM3_VERSION:-v1.14.4}"
OUT="${REPO_ROOT}/rendered/${CLUSTER_NAME}.yaml"

# Fail fast with a useful message instead of letting clusterctl complain.
missing=0
for v in CLUSTER_NAME NAMESPACE KUBERNETES_VERSION CLUSTER_APIENDPOINT_HOST \
         IMAGE_URL IMAGE_CHECKSUM IMAGE_CHECKSUM_TYPE IMAGE_FORMAT; do
  if [ -z "${!v:-}" ]; then
    echo "missing required variable: ${v}"
    missing=1
  fi
done
if [ "${missing}" -ne 0 ]; then
  echo "Edit env/variables.env and re-run."
  exit 1
fi

if [ "${IMAGE_CHECKSUM}" = "sha256:REPLACE_ME" ]; then
  echo "IMAGE_CHECKSUM is still the placeholder. Pin the real value:"
  echo "  sha256sum $(basename "${IMAGE_URL}")"
  exit 1
fi

mkdir -p "${REPO_ROOT}/rendered"

clusterctl generate cluster "${CLUSTER_NAME}" \
  --infrastructure "metal3:${CAPM3_VERSION}" \
  --kubernetes-version "${KUBERNETES_VERSION}" \
  --control-plane-machine-count "${CONTROL_PLANE_MACHINE_COUNT}" \
  --worker-machine-count "${WORKER_MACHINE_COUNT}" \
  --target-namespace "${NAMESPACE}" \
  > "${OUT}"

echo "Rendered: ${OUT}"
echo
echo "Review before applying — especially the host selectors:"
echo "  yq 'select(.kind==\"Metal3MachineTemplate\") | .spec.template.spec.hostSelector' ${OUT}"
echo
echo "Apply with:"
echo "  kubectl apply -f ${OUT}"
