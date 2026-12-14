#!/usr/bin/env bash
# 15-emulated-hosts.sh — Path A: libvirt VMs registered as BareMetalHosts.
#
# Creates N UEFI QEMU/KVM VMs on an isolated libvirt network, fronts each with
# sushy-tools as a Redfish endpoint, runs a local Ironic (api+conductor+httpd)
# and renders one BMH per VM. No physical BMC, no DHCP/TFTP on the host's
# primary interface.
#
#   make emu-up      -> ./scripts/15-emulated-hosts.sh up
#   make emu-sushy   -> ./scripts/15-emulated-hosts.sh sushy
#   make emu-ironic  -> ./scripts/15-emulated-hosts.sh ironic
#   make emu-bmh     -> ./scripts/15-emulated-hosts.sh bmh
#   make emu-provision -> ./scripts/15-emulated-hosts.sh provision
#   make emu-cycle   -> ./scripts/15-emulated-hosts.sh cycle
#   make emu-status  -> ./scripts/15-emulated-hosts.sh status
#   make emu-down    -> ./scripts/15-emulated-hosts.sh down
#
# Subcommands, in the order they must run:
#   up        libvirt network + VMs (requires 10/20 to have run first? no)
#   sushy     sushy-tools container on the kind docker network
#   ironic    IPA images + Ironic + httpd containers (host network)
#   bmh       render and apply one BareMetalHost per VM
#   provision   deploy an image to the first host (default: cirros, proven)
#   deprovision remove spec.image, wait for `available`
#   cycle       provision -> deprovision -> provision
#   status    one-screen report
#   down      delete BMHs and VMs (keeps the kind cluster)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
[ -f "${REPO_ROOT}/env/variables.env" ] && source "${REPO_ROOT}/env/variables.env"

NS="${NAMESPACE:-metal3}"
NODES="${EMU_NODES:-3}"
VCPU="${EMU_VCPU:-4}"
MEM_MIB="${EMU_MEM_MIB:-4096}"
DISK_GB="${EMU_DISK_GB:-20}"
NET="${EMU_NET:-metal3-provisioning}"
PROV_IP="${EMU_PROVISIONING_IP:-172.22.0.1}"
MAC_PREFIX="${EMU_MAC_PREFIX:-52:54:00:aa:bb:}"
SHARED="${IRONIC_SHARED:-/opt/metal3/ironic}"
IPA_URL="${IPA_IMAGE_URL:-https://tarballs.opendev.org/openstack/ironic-python-agent/dib/ipa-centos9-stable-2026.1.tar.gz}"
IRONIC_IMAGE="${IRONIC_IMAGE:-quay.io/metal3-io/ironic:v39.0.1}"
SUSHY_IMAGE="${SUSHY_IMAGE:-quay.io/metal3-io/sushy-tools:latest}"
KIND_NET="${KIND_NETWORK:-kind}"
STATE="${REPO_ROOT}/rendered/emulated"
HTTP_PORT="${IRONIC_HTTP_PORT:-6180}"

log()  { printf '\033[1m==>\033[0m %s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing $1"; }

vm_name()  { printf 'emu-node%02d' "$1"; }
vm_mac()   { printf '%s%02d' "${MAC_PREFIX}" "$1"; }
kind_gw()  { docker network inspect "${KIND_NET}" \
  -f '{{range .IPAM.Config}}{{if .Gateway}}{{.Gateway}} {{end}}{{end}}' \
  | tr ' ' '\n' | grep -E '^[0-9]+\.' | head -1; }

# --- up ---------------------------------------------------------------------
cmd_up() {
  need virsh; need qemu-img
  [ -e /dev/kvm ] || die "/dev/kvm absent: enable nested virt"
  virsh net-info "${NET}" >/dev/null 2>&1 || virsh net-define /dev/stdin <<EOF
<network>
  <name>${NET}</name>
  <forward mode='none'/>
  <bridge name='virbr1' stp='on' delay='0'/>
  <ip address='${PROV_IP}' netmask='255.255.255.0'>
    <dhcp><range start='172.22.0.10' end='172.22.0.100'/></dhcp>
  </ip>
</network>
EOF
  virsh net-start "${NET}" 2>/dev/null || true
  virsh net-autostart "${NET}" >/dev/null

  # sushy-tools' libvirt driver copies media through a pool named "default".
  if ! virsh pool-info default >/dev/null 2>&1; then
    virsh pool-define-as default dir --target /var/lib/libvirt/images
    virsh pool-build default && virsh pool-start default
    virsh pool-autostart default >/dev/null
  fi

  local i name mac disk nvram
  for i in $(seq 1 "${NODES}"); do
    name="$(vm_name "${i}")"; mac="$(vm_mac "${i}")"
    disk="/var/lib/libvirt/images/${name}.qcow2"
    nvram="/var/lib/libvirt/qemu/nvram/${name}_VARS.fd"
    if virsh dominfo "${name}" >/dev/null 2>&1; then
      log "${name} already defined"; continue
    fi
    [ -f "${disk}" ] || qemu-img create -f qcow2 "${disk}" "${DISK_GB}G" >/dev/null
    cp /usr/share/OVMF/OVMF_VARS_4M.fd "${nvram}"
    mkdir -p "${STATE}"
    cat > "${STATE}/${name}.xml" <<EOF
<domain type='kvm'>
  <name>${name}</name>
  <memory unit='MiB'>${MEM_MIB}</memory>
  <vcpu>${VCPU}</vcpu>
  <os firmware='efi'>
    <type arch='x86_64' machine='q35'>hvm</type>
    <loader readonly='yes' type='pflash'>/usr/share/OVMF/OVMF_CODE_4M.fd</loader>
    <nvram>${nvram}</nvram>
    <boot dev='hd'/>
  </os>
  <features><acpi/><apic/></features>
  <cpu mode='host-passthrough' check='none'/>
  <devices>
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2'/>
      <source file='${disk}'/>
      <target dev='vda' bus='virtio'/>
      <serial>${name^^}DISK01</serial>
    </disk>
    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <target dev='sda' bus='sata'/>
      <readonly/>
    </disk>
    <interface type='network'>
      <mac address='${mac}'/>
      <source network='${NET}'/>
      <model type='virtio'/>
    </interface>
    <serial type='pty'><target port='0'/></serial>
    <console type='pty'><target type='serial' port='0'/></console>
  </devices>
</domain>
EOF
    virsh define "${STATE}/${name}.xml" >/dev/null
    virsh start "${name}" >/dev/null
    log "${name} $(virsh domuuid "${name}") mac=${mac}"
  done
}

# --- sushy ------------------------------------------------------------------
cmd_sushy() {
  need docker
  docker network inspect "${KIND_NET}" >/dev/null 2>&1 || die "kind network '${KIND_NET}' not found; run 10-create-kind-mgmt.sh"
  mkdir -p "${SHARED}/vmedia"
  chmod a+rwx "${SHARED}/vmedia"
  cat > "${STATE}/sushy-conf.py" <<EOF
SUSHY_EMULATOR_LIBVIRT_URI = 'qemu:///system'
SUSHY_EMULATOR_LISTEN_IP = '::'
SUSHY_EMULATOR_LISTEN_PORT = 8000
EOF
  docker rm -f sushy-tools >/dev/null 2>&1 || true
  docker run -d --name sushy-tools --network "${KIND_NET}" \
    -v /var/run/libvirt/libvirt-sock:/var/run/libvirt/libvirt-sock \
    -v /var/run/libvirt/libvirt-sock-ro:/var/run/libvirt/libvirt-sock-ro \
    -v "${SHARED}/vmedia:/vmedia" \
    -v "${STATE}/sushy-conf.py:/root/sushy/conf.py:ro" \
    -e TMPDIR=/vmedia "${SUSHY_IMAGE}" >/dev/null
  sleep 3
  log "sushy at $(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' sushy-tools):8000"
}

# --- ironic -----------------------------------------------------------------
cmd_ironic() {
  need docker; need curl
  mkdir -p "${SHARED}/html/images" "${SHARED}/tftpboot"
  if [ ! -f "${SHARED}/html/images/ironic-python-agent.kernel" ]; then
    log "fetching IPA from ${IPA_URL}"
    curl -sSL "${IPA_URL}" -o "${SHARED}/ipa.tar.gz"
    mkdir -p "${SHARED}/ipa" && tar xzf "${SHARED}/ipa.tar.gz" -C "${SHARED}/ipa"
    local k r
    k="$(find "${SHARED}/ipa" -name '*.kernel' | head -1)"
    r="$(find "${SHARED}/ipa" -name '*.initramfs' | head -1)"
    cp "${k}" "${SHARED}/html/images/ironic-python-agent.kernel"
    cp "${r}" "${SHARED}/html/images/ironic-python-agent.initramfs"
  fi
  chmod -R a+rX "${SHARED}"

  local env=(
    -e "PROVISIONING_IP=${PROV_IP}"
    -e "PROVISIONING_INTERFACE=virbr1"
    -e LISTEN_ALL_INTERFACES=true
    -e "IRONIC_IP=${PROV_IP}"
    -e "IRONIC_BASE_URL=http://${PROV_IP}:6385"
    -e "IRONIC_HTTP_URL=http://${PROV_IP}:${HTTP_PORT}"
    -e "HTTP_PORT=${HTTP_PORT}"
    -e IRONIC_TLS_SETUP=false
    -e IRONIC_USE_MARIADB=false
    -e "DEPLOY_KERNEL_URL=http://${PROV_IP}:${HTTP_PORT}/images/ironic-python-agent.kernel"
    -e "DEPLOY_RAMDISK_URL=http://${PROV_IP}:${HTTP_PORT}/images/ironic-python-agent.initramfs"
  )
  docker rm -f ironic ironic-httpd >/dev/null 2>&1 || true
  docker run -d --name ironic --network host \
    -v "${SHARED}:/shared" -v "${SHARED}/tftpboot:/tftpboot" \
    "${env[@]}" --entrypoint /bin/runironic "${IRONIC_IMAGE}" >/dev/null
  docker run -d --name ironic-httpd --network host \
    -v "${SHARED}:/shared" "${env[@]}" \
    --entrypoint /bin/runhttpd "${IRONIC_IMAGE}" >/dev/null
  sleep 8
  curl -sf -o /dev/null "http://${PROV_IP}:6385/v1/" || die "ironic API not answering"
  log "ironic API http://${PROV_IP}:6385  images http://${PROV_IP}:${HTTP_PORT}/images/"
}

# --- bmh --------------------------------------------------------------------
cmd_bmh() {
  need kubectl; need jq
  local gw i name mac uuid addr tmpl
  gw="$(kind_gw)"
  tmpl="${REPO_ROOT}/cluster/emulated/bmh.yaml.tmpl"
  for i in $(seq 1 "${NODES}"); do
    name="$(vm_name "${i}")"; mac="$(vm_mac "${i}")"
    uuid="$(virsh domuuid "${name}")"
    addr="redfish-virtualmedia+http://$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' sushy-tools):8000/redfish/v1/Systems/${uuid}"
    # shellcheck disable=SC2016  # these are envsubst placeholders, not shell
    NAME="${name}" MAC="${mac}" BMC_ADDRESS="${addr}" NAMESPACE="${NS}" \
      envsubst '${NAME} ${MAC} ${BMC_ADDRESS} ${NAMESPACE}' < "${tmpl}" \
      | kubectl apply -f -
  done
  log "BMO endpoint must point at Ironic: kubectl -n baremetal-operator-system patch cm ironic --type merge -p '{\"data\":{\"IRONIC_ENDPOINT\":\"http://${gw}:6385/v1/\"}}'"
  kubectl -n "${NS}" get bmh -o wide
}

# --- provision --------------------------------------------------------------
wait_state() { # host, state, timeout_s
  local host="$1" want="$2" t="${3:-300}" i=0 state
  while [ "${i}" -lt "${t}" ]; do
    state="$(kubectl -n "${NS}" get bmh "${host}" \
      -o jsonpath='{.status.provisioning.state}' 2>/dev/null || true)"
    printf '  %s %s\n' "$(date +%H:%M:%S)" "${state:-<none>}"
    [ "${state}" = "${want}" ] && return 0
    sleep 5
    i=$((i + 5))
  done
  echo "--- status ---"
  kubectl -n "${NS}" get bmh "${host}" -o jsonpath='{.status.errorMessage}{"\n"}' || true
  return 1
}

# Deploy is where Path A usually dies, so the default is a proven path rather
# than a placeholder: a small bootable qcow2 served by the Ironic httpd on the
# provisioning network, written to /dev/vda through IPA. Override with
# IMAGE_URL/IMAGE_CHECKSUM to deploy your own node image.
cmd_provision() {
  need kubectl
  local host="${1:-$(vm_name 1)}"
  local img_name="cirros-0.6.2-x86_64-disk.img"
  local img_dir="${SHARED}/html/images"
  local url checksum
  # EMU_IMAGE_URL, not IMAGE_URL: IMAGE_URL in env/variables.env points at the
  # cluster node image on a real image server, which a VM on virbr1 cannot
  # reach. Using it here produces a deploy that hangs in `provisioning` for no
  # visible reason.
  if [ -n "${EMU_IMAGE_URL:-}" ]; then
    url="${EMU_IMAGE_URL}"
    checksum="${EMU_IMAGE_CHECKSUM:?set EMU_IMAGE_CHECKSUM alongside EMU_IMAGE_URL}"
  else
    need curl
    mkdir -p "${img_dir}"
    [ -s "${img_dir}/${img_name}" ] \
      || curl -fsSL -o "${img_dir}/${img_name}" \
           "https://download.cirros-cloud.net/0.6.2/${img_name}"
    url="http://${PROV_IP}:${HTTP_PORT}/images/${img_name}"
    checksum="$(sha256sum "${img_dir}/${img_name}" | awk '{print $1}')"
  fi
  log "provisioning ${host} from ${url}"
  # `format`, not `diskFormat`: the BareMetalHost image struct and the
  # Metal3MachineTemplate use different field names for the same thing.
  kubectl -n "${NS}" patch bmh "${host}" --type merge -p "{\"spec\":{
    \"rootDeviceHints\":{\"deviceName\":\"/dev/vda\"},
    \"image\":{\"url\":\"${url}\",\"checksum\":\"${checksum}\",
    \"checksumType\":\"${IMAGE_CHECKSUM_TYPE:-sha256}\",\"format\":\"${IMAGE_FORMAT:-qcow2}\"}}}" >/dev/null
  wait_state "${host}" provisioned 600
}

# Removing spec.image is the deprovision request: Ironic cleans the disk and the
# host returns to `available`. Re-provisioning it afterwards is the loop that
# matters — a lab that can only deploy once has not tested anything.
cmd_deprovision() {
  need kubectl
  local host="${1:-$(vm_name 1)}"
  log "deprovisioning ${host} (disk cleaning runs)"
  kubectl -n "${NS}" patch bmh "${host}" --type=json \
    -p '[{"op":"remove","path":"/spec/image"}]' >/dev/null
  wait_state "${host}" available 600
}

cmd_cycle() {
  local host="${1:-$(vm_name 1)}"
  cmd_provision "${host}"
  cmd_deprovision "${host}"
  cmd_provision "${host}"
  log "cycle complete: provisioned -> available -> provisioned"
}

cmd_status() {
  echo "== vms =="; virsh list --all
  echo "== bmh =="; kubectl -n "${NS}" get bmh -o wide 2>/dev/null || true
  echo "== ironic =="; docker ps --filter name=ironic --format '{{.Names}} {{.Status}}'
}

cmd_down() {
  need virsh
  for i in $(seq 1 "${NODES}"); do
    kubectl -n "${NS}" delete bmh "$(vm_name "${i}")" --ignore-not-found --timeout=120s || true
    virsh destroy "$(vm_name "${i}")" 2>/dev/null || true
    virsh undefine "$(vm_name "${i}")" --nvram 2>/dev/null || true
    rm -f "/var/lib/libvirt/images/$(vm_name "${i}").qcow2"
  done
  virsh net-destroy "${NET}" 2>/dev/null || true
  virsh net-undefine "${NET}" 2>/dev/null || true
  docker rm -f sushy-tools ironic ironic-httpd >/dev/null 2>&1 || true
  log "emulated lab removed; kind cluster untouched"
}

case "${1:-}" in
  up) cmd_up ;;
  sushy) cmd_sushy ;;
  ironic) cmd_ironic ;;
  bmh) cmd_bmh ;;
  provision) cmd_provision "${2:-}" ;;
  deprovision) cmd_deprovision "${2:-}" ;;
  cycle) cmd_cycle "${2:-}" ;;
  status) cmd_status ;;
  down) cmd_down ;;
  *) sed -n '2,25p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
