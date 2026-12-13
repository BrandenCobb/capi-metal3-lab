#!/usr/bin/env bash
# 05-resolve-versions.sh — resolve the newest *proven* provider set and record it.
#
# "Proven" is not "newest". A version enters the lock only when it is GA (no
# -rc/-beta/-alpha) AND every Metal3 component shares the CAPI minor, because
# that is the pairing upstream actually tests. Anything newer that breaks the
# pairing is reported in `held_back`, never installed.
#
# Usage:
#   ./scripts/05-resolve-versions.sh            resolve and report drift vs the lock
#   ./scripts/05-resolve-versions.sh --update   rewrite env/versions.lock.json
#   ./scripts/05-resolve-versions.sh --check    exit 1 on drift or stale lock (CI)
#
# Env:
#   GITHUB_TOKEN    optional; avoids the 60 req/hr anonymous limit
#   MAX_AGE_DAYS    lock age gate for --check (default 30)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK="${REPO_ROOT}/env/versions.lock.json"
OUT_ENV="${REPO_ROOT}/rendered/versions.env"
MAX_AGE_DAYS="${MAX_AGE_DAYS:-30}"

MODE="resolve"
case "${1:-}" in
  --update) MODE="update" ;;
  --check)  MODE="check" ;;
  "")       ;;
  *) echo "unknown flag: $1 (use --update or --check)" >&2; exit 2 ;;
esac

for bin in curl jq sha256sum; do
  command -v "${bin}" >/dev/null || { echo "missing dependency: ${bin}" >&2; exit 2; }
done

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

auth_args=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
  auth_args=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

fetch() { # repo -> json file
  local repo="$1" out="$2"
  curl -fsSL --retry 3 --retry-delay 2 \
    "${auth_args[@]}" \
    -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/${repo}/releases?per_page=100" > "${out}"
}

# GA tags only, newest first by semantic version.
ga_tags() { # json file
  jq -r '.[]
    | select(.prerelease == false and .draft == false)
    | select(.tag_name | test("^v?[0-9]+\\.[0-9]+\\.[0-9]+$"))
    | .tag_name' "$1" | sort -V -r
}

released() { # json file, tag
  jq -r --arg t "$2" '.[] | select(.tag_name == $t) | .published_at[0:10]' "$1"
}

asset_url() { # json file, tag, asset name
  jq -r --arg t "$2" --arg a "$3" \
    '[.[] | select(.tag_name == $t) | .assets[] | select(.name == $a) | .browser_download_url][0] // empty' "$1"
}

minor_num() { # v1.14.5 -> 14 ; v0.14.3 -> 14
  local t="${1#v}"
  awk -F. '{print $(NF-1)}' <<<"${t}"
}

pick_for_minor() { # tags-newline, minor -> highest tag
  local tags="$1" min="$2"
  grep -E "^v?[0-9]+\.${min}\.[0-9]+$" <<<"${tags}" | head -n1 || true
}

newest_of() { # tags-newline -> newest tag
  local tags="$1"
  head -n1 <<<"${tags}" || true
}

echo "== resolving upstream releases ==" >&2
for repo in kubernetes-sigs/cluster-api \
            metal3-io/cluster-api-provider-metal3 \
            metal3-io/baremetal-operator \
            metal3-io/ip-address-manager \
            metal3-io/ironic-standalone-operator \
            cert-manager/cert-manager; do
  name="${repo//\//_}"
  printf '  %-45s' "${repo}" >&2
  fetch "${repo}" "${TMP}/${name}.json"
  echo "$(jq 'length' "${TMP}/${name}.json") releases" >&2
done

CAPI="${TMP}/kubernetes-sigs_cluster-api.json"
CAPM3="${TMP}/metal3-io_cluster-api-provider-metal3.json"
BMO="${TMP}/metal3-io_baremetal-operator.json"
IPAM="${TMP}/metal3-io_ip-address-manager.json"
IRSO="${TMP}/metal3-io_ironic-standalone-operator.json"
CM="${TMP}/cert-manager_cert-manager.json"

CAPI_TAGS="$(ga_tags "${CAPI}")"
CAPM3_TAGS="$(ga_tags "${CAPM3}")"
BMO_TAGS="$(ga_tags "${BMO}")"
IPAM_TAGS="$(ga_tags "${IPAM}")"
IRSO_TAGS="$(ga_tags "${IRSO}")"
CM_TAGS="$(ga_tags "${CM}")"

# Walk CAPM3 minors newest-first; a minor is usable only if CAPI, BMO and IPAM
# all have a GA release on the same minor number. That is the pairing rule.
CAPI_MINOR=""
CAPM3_V=""
for tag in ${CAPM3_TAGS}; do
  [[ "${tag}" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
  min="$(minor_num "${tag}")"
  capi_v="$(pick_for_minor "${CAPI_TAGS}" "${min}")"
  bmo_v="$(pick_for_minor "${BMO_TAGS}" "${min}")"
  ipam_v="$(pick_for_minor "${IPAM_TAGS}" "${min}")"
  if [ -n "${capi_v}" ] && [ -n "${bmo_v}" ] && [ -n "${ipam_v}" ]; then
    CAPI_MINOR="${min}"
    CAPI_V="${capi_v}"; CAPM3_V="${tag}"; BMO_V="${bmo_v}"; IPAM_V="${ipam_v}"
    break
  fi
done

[ -n "${CAPI_MINOR}" ] || { echo "no GA release set shares a minor across CAPI/CAPM3/BMO/IPAM" >&2; exit 1; }
CAPI_MINOR_FULL="$(awk -F. '{print $1"."$2}' <<<"${CAPI_V#v}")"

IRSO_V="$(newest_of "${IRSO_TAGS}")"
CM_V="$(newest_of "${CM_TAGS}")"

echo "== selected set (CAPI minor ${CAPI_MINOR}) ==" >&2
printf '  %-22s %s\n' capi "${CAPI_V}" capm3 "${CAPM3_V}" bmo "${BMO_V}" ipam "${IPAM_V}" irso "${IRSO_V}" cert-manager "${CM_V}" >&2

# Manifest digests: the release asset is what actually gets applied, so pin its
# sha256. It makes an install reproducible without a registry round trip.
digest() { # repo json, tag, asset
  local url sha
  url="$(asset_url "$1" "$2" "$3")"
  if [ -z "${url}" ]; then echo "null"; return; fi
  sha="$(curl -fsSL --retry 3 "${url}" | sha256sum | awk '{print $1}')"
  echo "${sha}"
}

echo "== hashing release manifests ==" >&2
CAPI_SHA="$(digest "${CAPI}"  "${CAPI_V}"  cluster-api-components.yaml)"
CAPM3_SHA="$(digest "${CAPM3}" "${CAPM3_V}" infrastructure-components.yaml)"
BMO_SHA="$(digest "${BMO}"   "${BMO_V}"   baremetal-operator.yaml)"
IPAM_SHA="$(digest "${IPAM}" "${IPAM_V}"  ipam-components.yaml)"
IRSO_SHA="$(digest "${IRSO}" "${IRSO_V}"  install.yaml)"
CM_SHA="$(digest "${CM}"   "${CM_V}"    cert-manager.yaml)"

# Anything newer than the chosen set, and why it was not taken.
HELD="$(jq -n \
  --arg capi_new "$(newest_of "${CAPI_TAGS}")" --arg capi_pick "${CAPI_V}" \
  --arg capm3_new "$(newest_of "${CAPM3_TAGS}")" --arg capm3_pick "${CAPM3_V}" \
  --arg bmo_new "$(newest_of "${BMO_TAGS}")" --arg bmo_pick "${BMO_V}" \
  --arg ipam_new "$(newest_of "${IPAM_TAGS}")" --arg ipam_pick "${IPAM_V}" \
  '[
     (if $capi_new != "" and $capi_new != $capi_pick then {component:"cluster_api", newest:$capi_new, chosen:$capi_pick, reason:"newer CAPI minor has no GA CAPM3/BMO/IPAM on the same minor"} else empty end),
     (if $capm3_new != "" and $capm3_new != $capm3_pick then {component:"capm3", newest:$capm3_new, chosen:$capm3_pick, reason:"not GA, or does not share the selected CAPI minor"} else empty end),
     (if $bmo_new != "" and $bmo_new != $bmo_pick then {component:"bmo", newest:$bmo_new, chosen:$bmo_pick, reason:"not GA, or does not share the selected CAPI minor"} else empty end),
     (if $ipam_new != "" and $ipam_new != $ipam_pick then {component:"ipam", newest:$ipam_new, chosen:$ipam_pick, reason:"not GA, or does not share the selected CAPI minor"} else empty end)
   ]')"

NEW_LOCK="$(jq -n \
  --arg resolved "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg minor "${CAPI_MINOR_FULL}" \
  --arg capi "${CAPI_V}" --arg capi_rel "$(released "${CAPI}" "${CAPI_V}")" --arg capi_sha "${CAPI_SHA}" \
  --arg capm3 "${CAPM3_V}" --arg capm3_rel "$(released "${CAPM3}" "${CAPM3_V}")" --arg capm3_sha "${CAPM3_SHA}" \
  --arg bmo "${BMO_V}" --arg bmo_rel "$(released "${BMO}" "${BMO_V}")" --arg bmo_sha "${BMO_SHA}" \
  --arg ipam "${IPAM_V}" --arg ipam_rel "$(released "${IPAM}" "${IPAM_V}")" --arg ipam_sha "${IPAM_SHA}" \
  --arg irso "${IRSO_V}" --arg irso_rel "$(released "${IRSO}" "${IRSO_V}")" --arg irso_sha "${IRSO_SHA}" \
  --arg cm "${CM_V}" --arg cm_rel "$(released "${CM}" "${CM_V}")" --arg cm_sha "${CM_SHA}" \
  --argjson held "${HELD}" \
  '{
     policy: "latest-proven",
     policy_note: "GA only; every Metal3 component shares the CAPI minor. Newer-but-unpaired releases are listed in held_back and are not installed.",
     resolved_at: $resolved,
     compatibility: {capi_minor: $minor, rule: "CAPM3 minor == CAPI minor; BMO and IPAM minor == CAPM3 minor"},
     components: {
       cluster_api:    {repo:"kubernetes-sigs/cluster-api",            version:$capi,  released:$capi_rel,  manifest:"cluster-api-components.yaml",         manifest_url:("https://github.com/kubernetes-sigs/cluster-api/releases/download/"+$capi+"/cluster-api-components.yaml"),        manifest_sha256:$capi_sha},
       capm3:          {repo:"metal3-io/cluster-api-provider-metal3",  version:$capm3, released:$capm3_rel, manifest:"infrastructure-components.yaml",      manifest_url:("https://github.com/metal3-io/cluster-api-provider-metal3/releases/download/"+$capm3+"/infrastructure-components.yaml"), manifest_sha256:$capm3_sha},
       bmo:            {repo:"metal3-io/baremetal-operator",           version:$bmo,   released:$bmo_rel,   manifest:"baremetal-operator.yaml",             manifest_url:("https://github.com/metal3-io/baremetal-operator/releases/download/"+$bmo+"/baremetal-operator.yaml"),              manifest_sha256:$bmo_sha},
       ipam:           {repo:"metal3-io/ip-address-manager",           version:$ipam,  released:$ipam_rel,  manifest:"ipam-components.yaml",                manifest_url:("https://github.com/metal3-io/ip-address-manager/releases/download/"+$ipam+"/ipam-components.yaml"),               manifest_sha256:$ipam_sha},
       irso:           {repo:"metal3-io/ironic-standalone-operator",   version:$irso,  released:$irso_rel,  manifest:"install.yaml",                        manifest_url:("https://github.com/metal3-io/ironic-standalone-operator/releases/download/"+$irso+"/install.yaml"),                manifest_sha256:$irso_sha},
       cert_manager:   {repo:"cert-manager/cert-manager",              version:$cm,    released:$cm_rel,    manifest:"cert-manager.yaml",                   manifest_url:("https://github.com/cert-manager/cert-manager/releases/download/"+$cm+"/cert-manager.yaml"),                        manifest_sha256:$cm_sha}
     },
     held_back: $held
   }')"

mkdir -p "${REPO_ROOT}/rendered"

# The file every install step reads. Generated, never hand-edited.
{
  echo "# generated by scripts/05-resolve-versions.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ) — do not edit"
  echo "# source of truth: env/versions.lock.json"
  echo "export CAPI_VERSION=\"$(jq -r '.components.cluster_api.version' <<<"${NEW_LOCK}")\""
  echo "export CAPM3_VERSION=\"$(jq -r '.components.capm3.version' <<<"${NEW_LOCK}")\""
  echo "export BMO_VERSION=\"$(jq -r '.components.bmo.version' <<<"${NEW_LOCK}")\""
  echo "export IPAM_VERSION=\"$(jq -r '.components.ipam.version' <<<"${NEW_LOCK}")\""
  echo "export IRS_VERSION=\"$(jq -r '.components.irso.version' <<<"${NEW_LOCK}")\""
  echo "export CERT_MANAGER_VERSION=\"$(jq -r '.components.cert_manager.version' <<<"${NEW_LOCK}")\""
  echo "export CAPI_MINOR=\"$(jq -r '.compatibility.capi_minor' <<<"${NEW_LOCK}")\""
} > "${OUT_ENV}"

if [ "${MODE}" = "update" ]; then
  echo "${NEW_LOCK}" | jq '.' > "${LOCK}"
  echo "wrote ${LOCK}"
  echo "rendered ${OUT_ENV}"
  exit 0
fi

if [ ! -f "${LOCK}" ]; then
  echo "no lock at ${LOCK}; run ./scripts/05-resolve-versions.sh --update" >&2
  exit 1
fi

DRIFT=0
for key in cluster_api capm3 bmo ipam irso cert_manager; do
  old="$(jq -r --arg k "${key}" '.components[$k].version // "none"' "${LOCK}")"
  new="$(jq -r --arg k "${key}" '.components[$k].version // "none"' <<<"${NEW_LOCK}")"
  if [ "${old}" != "${new}" ]; then
    echo "drift: ${key} locked=${old} resolved=${new}"
    DRIFT=1
  fi
done

AGE_DAYS="$(( ( $(date -u +%s) - $(date -u -d "$(jq -r '.resolved_at' "${LOCK}")" +%s) ) / 86400 ))"
echo "lock age: ${AGE_DAYS}d (gate: ${MAX_AGE_DAYS}d)"

HELD_COUNT="$(jq 'length' <<<"${HELD}")"
if [ "${HELD_COUNT}" -gt 0 ]; then
  echo "held back (newer but not proven):"
  jq -r '.[] | "  \(.component): \(.newest) — \(.reason)"' <<<"${HELD}"
fi

case "${MODE}" in
  update)
    echo "${NEW_LOCK}" | jq '.' > "${LOCK}"
    echo "wrote ${LOCK}"
    ;;
  check)
    if [ "${DRIFT}" -ne 0 ]; then
      echo "FAIL: env/versions.lock.json is behind upstream. Run --update, review, commit." >&2
      exit 1
    fi
    if [ "${AGE_DAYS}" -gt "${MAX_AGE_DAYS}" ]; then
      echo "FAIL: lock is ${AGE_DAYS}d old (gate ${MAX_AGE_DAYS}d). Re-resolve and re-validate." >&2
      exit 1
    fi
    echo "OK: lock matches upstream proven set and is fresh"
    ;;
  resolve)
    [ "${DRIFT}" -eq 0 ] || echo "run --update to refresh the lock (then re-run the validation gate before installing)"
    echo "rendered ${OUT_ENV}"
    ;;
esac
