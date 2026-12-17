#!/usr/bin/env bash
# 30-register-hosts.sh — render BareMetalHost manifests from hosts.env and apply.
# Does not invent hosts: if cluster/hosts.env is missing, it prints the template and exits.
#
# Inventory line (12 fields):
#   NAME|BMC_ADDRESS|BMC_USER|BMC_PASS|BOOT_MAC|ROLE|ROOT_WWN|STATE|RACK|GPU_MODEL|GPU_COUNT|DESCRIPTION
#
# The 8-field form without STATE..GPU_COUNT is still accepted (state defaults to
# ready, no rack/GPU labels). STATE is validated against a fixed set so a typo
# cannot leave a host silently unselectable by every hostSelector.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
[ -f "${REPO_ROOT}/env/variables.env" ] && source "${REPO_ROOT}/env/variables.env"

NAMESPACE="${NAMESPACE:-metal3}"
HOSTS_FILE="${REPO_ROOT}/cluster/hosts.env"
OUT="${REPO_ROOT}/rendered/hosts.yaml"

mkdir -p "${REPO_ROOT}/rendered"

if [ ! -f "${HOSTS_FILE}" ]; then
  cat <<'EOF'
No cluster/hosts.env found.

Copy the template and fill in one line per physical host:

  cp cluster/hosts.env.example cluster/hosts.env
  $EDITOR cluster/hosts.env

Each line (12 fields):
  NAME|BMC_ADDRESS|BMC_USER|BMC_PASS|BOOT_MAC|ROLE|ROOT_WWN|STATE|RACK|GPU_MODEL|GPU_COUNT|DESCRIPTION

STATE must be one of: ready, quarantined, maintenance.
The older 8-field form ending at DESCRIPTION is still accepted.
EOF
  exit 1
fi

valid_state() {
  case "$1" in
    ready|quarantined|maintenance) return 0 ;;
    *) return 1 ;;
  esac
}

: > "${OUT}"

while IFS='|' read -r name bmc_addr bmc_user bmc_pass boot_mac role root_wwn f8 f9 f10 f11 f12; do
  case "${name}" in ''|'#'*) continue ;; esac

  # Accept both the 8-field legacy line and the 12-field labelled line.
  if [ -n "${f12}" ]; then
    state="${f8}"; rack="${f9}"; gpu_model="${f10}"; gpu_count="${f11}"; desc="${f12}"
  elif [ -n "${f11}" ]; then
    # Missing DESCRIPTION but otherwise 12-field shaped: tolerate it.
    state="${f8}"; rack="${f9}"; gpu_model="${f10}"; gpu_count="${f11}"; desc=""
  else
    state="ready"; rack=""; gpu_model=""; gpu_count=""; desc="${f8}"
  fi

  if ! valid_state "${state}"; then
    echo "ERROR: ${name}: invalid STATE '${state}' (expected ready|quarantined|maintenance)" >&2
    exit 2
  fi
  if [ -n "${gpu_count}" ] && ! [[ "${gpu_count}" =~ ^[0-9]+$ ]]; then
    echo "ERROR: ${name}: GPU_COUNT '${gpu_count}' is not a number" >&2
    exit 2
  fi
  if [ -n "${gpu_count}" ] && [ -z "${gpu_model}" ]; then
    echo "ERROR: ${name}: GPU_COUNT set without GPU_MODEL" >&2
    exit 2
  fi
  if ! [[ "${boot_mac}" =~ ^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$ ]]; then
    echo "ERROR: ${name}: BOOT_MAC '${boot_mac}' is not a MAC address" >&2
    exit 2
  fi

  # Labels are the only scheduler that binds a Machine to a host
  # (Metal3MachineTemplate.spec.template.spec.hostSelector). Emit only the
  # labels that are set so empty values match nothing.
  labels="$(printf '    role: "%s"\n    cluster: "%s"\n    state: "%s"' \
    "${role}" "${CLUSTER_NAME:-lab-01}" "${state}")"
  if [ -n "${rack}" ]; then
    labels="${labels}$(printf '\n    rack: "%s"' "${rack}")"
  fi
  if [ -n "${gpu_model}" ]; then
    labels="${labels}$(printf '\n    gpu-model: "%s"' "${gpu_model}")"
  fi
  if [ -n "${gpu_count}" ]; then
    labels="${labels}$(printf '\n    gpu-count: "%s"' "${gpu_count}")"
  fi

  cat >> "${OUT}" <<EOF
---
apiVersion: v1
kind: Secret
metadata:
  name: ${name}-bmc
  namespace: ${NAMESPACE}
type: Opaque
stringData:
  username: ${bmc_user}
  password: ${bmc_pass}
---
apiVersion: metal3.io/v1alpha1
kind: BareMetalHost
metadata:
  name: ${name}
  namespace: ${NAMESPACE}
  labels:
${labels}
spec:
  online: true
  bootMode: UEFI
  bootMACAddress: "${boot_mac}"
  automatedCleaningMode: metadata
  bmc:
    address: "${bmc_addr}"
    credentialsName: ${name}-bmc
  rootDeviceHints:
    wwn: "${root_wwn}"
  description: "${desc}"
EOF
done < "${HOSTS_FILE}"

echo "Rendered: ${OUT}"
echo
echo "WARNING: this file contains BMC passwords in plaintext."
echo "         It is gitignored. Do not move it into the repo."
echo
read -r -p "Apply to the management cluster? [y/N] " reply
case "${reply}" in
  y|Y) kubectl apply -n "${NAMESPACE}" -f "${OUT}"
       echo "Watch: kubectl -n ${NAMESPACE} get bmh -w" ;;
  *)   echo "Not applied. File left at ${OUT}." ;;
esac
