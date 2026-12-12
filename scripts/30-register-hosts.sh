#!/usr/bin/env bash
# 30-register-hosts.sh — render BareMetalHost manifests from hosts.env and apply.
# Does not invent hosts: if cluster/hosts.env is missing, it prints the template and exits.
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

Each line: NAME|BMC_ADDRESS|BMC_USER|BMC_PASS|BOOT_MAC|ROLE|ROOT_WWN|DESCRIPTION
EOF
  exit 1
fi

: > "${OUT}"

while IFS='|' read -r name bmc_addr bmc_user bmc_pass boot_mac role root_wwn desc; do
  case "${name}" in ''|'#'*) continue ;; esac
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
    role: ${role}
    cluster: ${CLUSTER_NAME:-lab-01}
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
