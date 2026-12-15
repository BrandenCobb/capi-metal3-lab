# shellcheck shell=bash
# Shared version loader. env/versions.lock.json is the source of truth;
# rendered/versions.env is generated from it by scripts/05-resolve-versions.sh.
# Install scripts call load_versions so a hand-edited variable in
# env/variables.env cannot silently break the proven pairing.

load_versions() { # repo_root
  local root="$1"
  if [ -f "${root}/rendered/versions.env" ]; then
    # shellcheck source=/dev/null
    source "${root}/rendered/versions.env"
  elif [ -f "${root}/env/versions.lock.json" ] && command -v jq >/dev/null 2>&1; then
    local lock="${root}/env/versions.lock.json"
    CAPI_VERSION="$(jq -r '.components.cluster_api.version' "${lock}")"
    CAPM3_VERSION="$(jq -r '.components.capm3.version' "${lock}")"
    BMO_VERSION="$(jq -r '.components.bmo.version' "${lock}")"
    IPAM_VERSION="$(jq -r '.components.ipam.version' "${lock}")"
    IRS_VERSION="$(jq -r '.components.irso.version' "${lock}")"
    CERT_MANAGER_VERSION="$(jq -r '.components.cert_manager.version' "${lock}")"
    CAPI_MINOR="$(jq -r '.compatibility.capi_minor' "${lock}")"
  fi
}
