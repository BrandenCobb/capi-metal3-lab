#!/usr/bin/env bash
# 55-crd-contract.sh — prove the manifests against the real API server.
#
# Why this exists: `yamllint`, `kubeconform` and `envsubst` all pass on objects
# the API server rejects. Renamed fields, changed reference shapes, empty-list
# minimums and group/version drift are invisible to static tools and only surface
# at apply time — usually on a host you are trying to rebuild. So this script
# does the only check that catches provider API drift: install the CRDs from the
# locked release manifests, then `kubectl apply --dry-run=server` every manifest
# in cluster/.
#
# It is also the CI proof that the documented install order works:
#   cert-manager -> BMO (BareMetalHost CRD) -> CAPI core -> CAPM3 -> IPAM
# Reverse BMO and CAPM3 and CAPM3 crash-loops on a missing CRD. That failure is
# asserted here rather than described in a README.
#
# Everything runs in a throwaway kind cluster. Nothing touches a real cluster.
#
# Usage:
#   ./scripts/55-crd-contract.sh          run, then delete the cluster
#   KEEP=1 ./scripts/55-crd-contract.sh   leave the cluster for inspection
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK="${REPO_ROOT}/env/versions.lock.json"
WORK="${REPO_ROOT}/rendered/contract"
CLUSTER="${CONTRACT_CLUSTER:-capi-contract}"
KEEP="${KEEP:-0}"

for bin in kind kubectl curl jq envsubst sha256sum; do
  command -v "${bin}" >/dev/null || { echo "missing dependency: ${bin}" >&2; exit 2; }
done
[ -f "${LOCK}" ] || { echo "missing ${LOCK}; run make versions-update" >&2; exit 2; }

mkdir -p "${WORK}"

cleanup() {
  if [ "${KEEP}" = "1" ]; then
    echo "-- cluster ${CLUSTER} kept (KEEP=1)"
    return
  fi
  kind delete cluster --name "${CLUSTER}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

lock_get() { jq -r --arg c "$1" --arg f "$2" '.components[$c][$f] // empty' "${LOCK}"; }

# Provider release manifests ship clusterctl-style placeholders such as
# ${CAPI_INSECURE_DIAGNOSTICS:=false}. `kubectl apply` does not substitute them,
# and the controller dies on `invalid argument "${...}" for --insecure-diagnostics`.
# clusterctl does this substitution for you; applying the raw manifest does not,
# so render it here: resolve `:-`/`:=` defaults, then envsubst the rest.
render_manifest() { # in, out
  local in="$1" out="$2" ref='$'
  sed -E \
    -e 's/\$\{[A-Za-z_][A-Za-z0-9_]*:-([^}]*)\}/\1/g' \
    -e 's/\$\{[A-Za-z_][A-Za-z0-9_]*:=([^}]*)\}/\1/g' \
    "${in}" | envsubst > "${out}"
  if grep -qF "${ref}{" "${out}"; then
    echo "unresolved placeholders remain in ${in}:" >&2
    grep -oE "\$\{[A-Za-z_][A-Za-z0-9_]*[^}]*\}" "${out}" | sort -u | head -10 >&2
    return 1
  fi
}

# Download a component's release manifest and verify it against the pinned
# digest. A mismatch means the lock no longer describes what upstream serves —
# which is exactly the thing a tag cannot tell you.
fetch_verified() { # component key -> file path
  local comp="$1" key="$2" url sha out
  url="$(lock_get "${comp}" manifest_url)"
  sha="$(lock_get "${comp}" manifest_sha256)"
  out="${WORK}/${key}.yaml"
  if [ -s "${out}" ] && [ "$(sha256sum "${out}" | awk '{print $1}')" = "${sha}" ]; then
    echo "  ${key}: cached, digest ok"
    return
  fi
  curl -fsSL --retry 3 "${url}" -o "${out}"
  local got
  got="$(sha256sum "${out}" | awk '{print $1}')"
  if [ "${got}" != "${sha}" ]; then
    echo "DIGEST MISMATCH for ${comp}" >&2
    echo "  locked: ${sha}" >&2
    echo "  got:    ${got}" >&2
    echo "  Upstream re-cut the release, or the lock is stale. Investigate before installing." >&2
    exit 1
  fi
  echo "  ${key}: downloaded, digest ok"
}

echo "== 1. verifying locked release manifests =="
fetch_verified cert_manager cert-manager
fetch_verified bmo bmo
fetch_verified cluster_api capi
fetch_verified capm3 capm3
fetch_verified ipam ipam

if [ -n "${REUSE_CONTEXT:-}" ]; then
  echo "== 2/3. reusing context ${REUSE_CONTEXT} (no install, dry-run only) =="
  kubectl config use-context "${REUSE_CONTEXT}" >/dev/null
  trap - EXIT
else

echo "== 2. throwaway cluster =="
if kind get clusters | grep -qx "${CLUSTER}"; then
  echo "  reusing existing kind cluster ${CLUSTER}"
else
  kind create cluster --name "${CLUSTER}" --wait 120s >/dev/null
fi
kubectl config use-context "kind-${CLUSTER}" >/dev/null
kubectl create namespace metal3 --dry-run=client -o yaml | kubectl apply -f - >/dev/null

wait_deploy() { # namespace, name, timeout
  kubectl -n "$1" wait --for=condition=Available "deployment/$2" --timeout=180s >/dev/null 2>&1 || true
}

# A CRD can be Established while its admission webhook has no endpoints yet, and
# then every dry run fails with "connection refused" — which looks like a schema
# error and is not one. Wait for the webhook Services themselves.
wait_webhook() { # namespace, service, timeout_s
  local ns="$1" svc="$2" t="${3:-240}" i=0
  while [ "${i}" -lt "${t}" ]; do
    if kubectl -n "${ns}" get endpoints "${svc}" \
         -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null | grep -q .; then
      echo "  webhook ready: ${ns}/${svc}"
      return 0
    fi
    sleep 3
    i=$((i + 3))
  done
  echo "  FAILED: ${ns}/${svc} has no endpoints after ${t}s" >&2
  kubectl -n "${ns}" get pods -o wide >&2 || true
  return 1
}


# Applying the raw release manifest is not the same as `clusterctl init`: the
# manifest ships `--feature-gates=MachinePool=true` only, so ClusterTopology and
# MachineTaintPropagation stay off and the API server rejects ClusterClass and
# Machine taints with "can be set only if the ... feature flag is enabled".
enable_gates() { # namespace, deployment, "gate=value,..."
  local ns="$1" dep="$2" extra="$3" cur idx over merged
  cur="$(kubectl -n "${ns}" get deploy "${dep}" -o json \
    | jq -r '[.spec.template.spec.containers[0].args[] | select(startswith("--feature-gates="))][0] | sub("--feature-gates="; "")')"
  idx="$(kubectl -n "${ns}" get deploy "${dep}" -o json \
    | jq -r '.spec.template.spec.containers[0].args | to_entries[] | select(.value|startswith("--feature-gates=")) | .key' | head -1)"
  if [ -z "${idx}" ] || [ "${idx}" = "null" ]; then
    echo "  no --feature-gates arg on ${dep}; refusing to guess" >&2
    return 1
  fi
  over="$(jq -cn --arg s "${extra}" '$s | split(",") | map(split("=") | {(.[0]): (.[1] // "true")}) | add')"
  # Replace existing keys rather than appending duplicates: the manifests ship
  # explicit ClusterTopology=false / MachineTaintPropagation=false, and a second
  # --feature-gates flag would be a coin flip on which value wins.
  merged="$(jq -rn --arg cur "${cur}" --argjson over "${over}" '
    ($cur | split(",") | map(split("=") | {(.[0]): (.[1] // "true")}) | add) + $over
    | to_entries | map("\(.key)=\(.value)") | join(",")')"
  kubectl -n "${ns}" patch deploy "${dep}" --type=json \
    -p "[{\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/args/${idx}\",\"value\":\"--feature-gates=${merged}\"}]" >/dev/null
  kubectl -n "${ns}" rollout status "deploy/${dep}" --timeout=180s >/dev/null
  echo "  feature gates: ${merged}"
}

echo "== 3. install in the documented order =="
echo "  cert-manager"
render_manifest "${WORK}/cert-manager.yaml" "${WORK}/cert-manager.rendered.yaml"
kubectl apply -f "${WORK}/cert-manager.rendered.yaml" >/dev/null
kubectl -n cert-manager wait --for=condition=Available deployment --all --timeout=240s >/dev/null

echo "  baremetal-operator (creates the BareMetalHost CRD first, on purpose)"
render_manifest "${WORK}/bmo.yaml" "${WORK}/bmo.rendered.yaml"
kubectl apply -f "${WORK}/bmo.rendered.yaml" >/dev/null
kubectl wait --for=condition=Established --timeout=120s crd/baremetalhosts.metal3.io >/dev/null

echo "  cluster-api core"
render_manifest "${WORK}/capi.yaml" "${WORK}/capi.rendered.yaml"
kubectl apply -f "${WORK}/capi.rendered.yaml" >/dev/null
kubectl wait --for=condition=Established --timeout=180s crd/machinedeployments.cluster.x-k8s.io >/dev/null
kubectl wait --for=condition=Established --timeout=180s crd/kubeadmconfigs.bootstrap.cluster.x-k8s.io >/dev/null
wait_deploy capi-system capi-controller-manager
enable_gates capi-system capi-controller-manager "ClusterTopology=true,MachineTaintPropagation=true"
enable_gates capi-kubeadm-control-plane-system capi-kubeadm-control-plane-controller-manager "ClusterTopology=true"

echo "  capm3"
render_manifest "${WORK}/capm3.yaml" "${WORK}/capm3.rendered.yaml"
kubectl apply -f "${WORK}/capm3.rendered.yaml" >/dev/null
kubectl wait --for=condition=Established --timeout=180s crd/metal3machinetemplates.infrastructure.cluster.x-k8s.io >/dev/null

echo "  ipam"
render_manifest "${WORK}/ipam.yaml" "${WORK}/ipam.rendered.yaml"
kubectl apply -f "${WORK}/ipam.rendered.yaml" >/dev/null
kubectl wait --for=condition=Established --timeout=120s crd/ipaddressclaims.ipam.cluster.x-k8s.io >/dev/null

echo "  waiting for admission webhooks to serve"
wait_webhook cert-manager cert-manager-webhook 180
wait_webhook baremetal-operator-system baremetal-operator-webhook-service 240
wait_webhook capi-system capi-webhook-service 240
wait_webhook capi-kubeadm-bootstrap-system capi-kubeadm-bootstrap-webhook-service 240
wait_webhook capi-kubeadm-control-plane-system capi-kubeadm-control-plane-webhook-service 240
wait_webhook capm3-system capm3-webhook-service 240

fi

echo "== 4. dry-running every manifest against the live API =="
# Fixed fixture values. They only have to be schema-valid, not real.
export CLUSTER_NAME=contract-lab
export NAMESPACE=metal3
export KUBERNETES_VERSION=v1.34.1
export IMAGE_URL=http://image.example.com/ubuntu-24.04-v1.34.1.qcow2
export IMAGE_CHECKSUM=sha256:0000000000000000000000000000000000000000000000000000000000000000
export IMAGE_CHECKSUM_TYPE=sha256
export IMAGE_FORMAT=qcow2
export ROOT_DEVICE_WWN=0x5000c500a1b2c3d4
export GPU_FAILURE_DOMAIN=rack-12
export CLUSTER_APIENDPOINT_HOST=api.contract.example.com
export CLUSTER_APIENDPOINT_PORT=6443

FAIL=0
CHECKED=0
while IFS= read -r f; do
  case "${f}" in *values.yaml) continue ;; esac
  # Namespaces must exist before anything namespaced can be dry-run, and a
  # dry-run never creates them. Create just the Namespace documents for real —
  # this is a throwaway cluster (or an explicit REUSE_CONTEXT).
  if grep -q '^kind: Namespace' "${f}"; then
    awk 'BEGIN{RS="---"} /kind: Namespace/ {print $0 "\n---"}' "${f}" | kubectl apply -f - >/dev/null
  fi
  CHECKED=$((CHECKED + 1))
  # Admission webhooks can still be mid-rollout (endpoints exist, pod restarting
  # after a feature-gate patch). "failed to call webhook" is transient infra
  # noise, not a schema verdict — retry briefly before failing the manifest.
  ok=0
  for _ in $(seq 1 10); do
    if envsubst < "${f}" | kubectl apply --dry-run=server -f - >/dev/null 2>"${WORK}/err.txt"; then
      ok=1
      break
    fi
    if grep -qE 'failed to call webhook|connection refused|dial tcp' "${WORK}/err.txt"; then
      sleep 3
      continue
    fi
    break
  done
  if [ "${ok}" -eq 1 ]; then
    printf '  ok    %s\n' "${f#"${REPO_ROOT}"/}"
  else
    printf '  FAIL  %s\n' "${f#"${REPO_ROOT}"/}"
    sed 's/^/        /' "${WORK}/err.txt"
    FAIL=1
  fi
done < <(find "${REPO_ROOT}/cluster" -name '*.yaml' | sort)

echo
echo "checked ${CHECKED} manifests, failures: ${FAIL}"
[ "${FAIL}" -eq 0 ] || exit 1
echo "contract holds: every manifest is accepted by the locked provider APIs"
