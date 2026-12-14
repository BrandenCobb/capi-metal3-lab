# 10 — Emulated bare-metal lab (Path A)

Path A replaces the BMC and the server with libvirt/QEMU and `sushy-tools`.
You get the real Metal3 control flow — power on, virtual media, IPA boot,
inspection, cleaning, deploy — against a redfish endpoint that answers
Redfish over HTTP. What you do not get is firmware, and the timings are
nothing like real hardware.

This doc covers only the emulation layer. The management cluster itself is
`10-create-kind-mgmt.sh` + `20-install-providers.sh`; host lifecycle semantics
are `04-register-hosts.md`.

## Prerequisites

| Requirement | Why |
|---|---|
| `/dev/kvm` and nested virtualisation | Three VMs at 4 vCPU each on a laptop is not viable without KVM |
| `qemu-system-x86`, `qemu-utils`, `libvirt-daemon-system`, `libvirt-clients`, `virtinst`, OVMF | `apt-get install -y qemu-system-x86 qemu-utils libvirt-daemon-system libvirt-clients virtinst ovmf` |
| `libvirtd` running, you in the `libvirt` group (or root) | `systemctl start libvirtd`, `virsh -c qemu:///system list` |
| ~10 GB free in `/var/lib/libvirt/images` | 3 × 20 GB sparse qcow2 is ~1 GB on disk until written; IPA ISO adds ~1 GB |
| Docker, and the kind cluster from `10-create-kind-mgmt.sh` | sushy-tools joins the kind Docker network so BMO can reach it by IP |
| Free host ports 6385 (Ironic), 6180 (Ironic httpd), 8000 (inside the sushy container only) | Pick different ones via `IRONIC_HTTP_PORT` / `EMU_*` if occupied |
| No DHCP on the host's primary NIC from this lab | The VMs live on an isolated libvirt bridge (`virbr1`, 172.22.0.0/24) with libvirt's own dnsmasq |

Validated with libvirt 12.0.0, QEMU 10.2.1, OVMF 2025.11 on Ubuntu 26.04.

## Architecture

```
                    kind cluster (docker network "kind")
  +---------------------------------------------------------------+
  |  BMO (baremetal-operator-system)                              |
  |    IRONIC_ENDPOINT = http://<docker-gw>:6385/v1/               |
  |    BMC address     = redfish-virtualmedia+http://<sushy-ip>:8000/
  +-----------------------------+---------------------------------+
                                | HTTP (Redfish + Ironic API)
                    docker host | 172.24.0.1 / 172.22.0.1
  +-----------------------------v---------------------------------+
  |  sushy-tools (container, --network kind)                      |
  |    qemu:///system over /var/run/libvirt/libvirt-sock{,-ro}    |
  |    system id = libvirt domain UUID                            |
  |                                                               |
  |  ironic + ironic-httpd (containers, --network host)           |
  |    API :6385, images :6180, IPA kernel/initramfs in /shared   |
  |                                                               |
  |  libvirt network metal3-provisioning  virbr1  172.22.0.1/24   |
  |    +-- emu-node01  UEFI q35, 4 vCPU, 4 GiB, 20 GiB, .0.11     |
  |    +-- emu-node02  same, .0.12                                |
  |    +-- emu-node03  same, .0.13                                |
  +---------------------------------------------------------------+
```

The chain for one host:

1. `BareMetalHost` (bmc.address = sushy URL with the domain UUID) reconciles.
2. BMO → sushy: power on, then `VirtualMedia.InsertMedia` with the IPA ISO boot
   URL published by Ironic (`http://172.22.0.1:6180/redfish/boot-<node>.iso`).
3. sushy attaches that ISO as a CD-ROM on the libvirt domain and reboots it.
4. The VM boots IPA over UEFI, DHCPs from libvirt, and calls back to Ironic at
   `http://172.22.0.1:6385`.
5. Ironic stores the inventory; BMO copies it into `status.hardware`.
6. Automatic cleaning (`metadata` mode) erases the partition table via IPA.
7. On `spec.image`, Ironic writes the qcow2 to `/dev/vda` and boots it.

## Commands

```bash
cp env/variables.example.env env/variables.env
make check && make mgmt && make providers      # kind + BMO + CAPI + CAPM3

./scripts/15-emulated-hosts.sh up       # network, storage pool, 3 UEFI VMs
./scripts/15-emulated-hosts.sh sushy    # redfish endpoint on the kind network
./scripts/15-emulated-hosts.sh ironic   # IPA images + Ironic + httpd

# Point BMO at the local Ironic. The gateway of the kind docker network is
# how a pod reaches a host-network process.
GW=$(docker network inspect kind \
  -f '{{range .IPAM.Config}}{{if .Gateway}}{{.Gateway}} {{end}}{{end}}' \
  | tr ' ' '\n' | grep -E '^[0-9]+\.' | head -1)
kubectl -n baremetal-operator-system patch cm ironic --type merge \
  -p "{\"data\":{\"IRONIC_ENDPOINT\":\"http://${GW}:6385/v1/\"}}"
kubectl -n baremetal-operator-system rollout restart deploy/baremetal-operator-controller-manager

./scripts/15-emulated-hosts.sh bmh      # secret + BMH per VM
kubectl -n metal3 get bmh -w           # registering -> inspecting -> available
./scripts/15-emulated-hosts.sh status
./scripts/15-emulated-hosts.sh down     # BMHs + VMs; kind is left alone
```

`up`, `sushy`, `ironic` and `bmh` are idempotent: re-running skips defined
domains, recreates containers, and re-applies manifests.

## What this simulates faithfully

- The `BareMetalHost` state machine: `registering`, `inspecting`, `available`,
  `provisioning`, `provisioned`, `deprovisioning`, and the cleaning steps
  between them.
- Redfish power control and `VirtualMedia.InsertMedia`/`EjectMedia`, including
  the boot-source override (`Cd`/`Hdd`).
- Ironic node/port/chassis lifecycle, IPA inspection, and the inventory →
  `status.hardware` pipeline.
- Real image writing: Ironic streams the qcow2 to `/dev/vda` through IPA.
- The `rootDeviceHints` trap, and the fact that the default hint is `/dev/sda`.

## What it does NOT simulate

| Not simulated | Consequence |
|---|---|
| Real BMC firmware (iDRAC/iLO/Supermicro) | Vendor quirks, licence-gated virtual media, flaky Redfish are absent |
| BIOS/UEFI setup, RAID, firmware update | `HostFirmwareSettings`, RAID interfaces, `FirmwareSchema` are no-ops or fake |
| Secure boot attestation | UEFI boots, but measured boot / TPM attestation is not modelled |
| Realistic timing | Power-on is milliseconds; a real server POSTs for minutes |
| Real disks | Cleaning/deploy hit a sparse qcow2 on the host filesystem, not a physical device |
| NIC firmware / PXE | No TFTP path; this lab uses virtual media only |
| sushy `Storage` resources | sushy answers `Storage` with an error; `status.hardware.storage` comes from IPA, not Redfish |
| Multi-node concurrency | Three VMs booting IPA at once is fine locally but not a scale test |

## Resource sizing

| Item | Per node | Total (3 nodes) |
|---|---|---|
| vCPU | 4 | 12 (overcommitted on an 8-core host is fine: IPA is idle most of the time) |
| RAM | 4096 MiB | 12 GiB (plus kind ~2 GiB, plus Ironic ~700 MiB) |
| Disk (sparse) | 20 GiB | ~1–2 GiB actual until images are written |
| IPA ISO (shared) | — | ~600 MiB cached in `/opt/metal3/ironic/html/images` |

Two nodes is enough for a control-plane + worker smoke test; one node is enough
to prove the lifecycle.

## Deploy, deprovision, and deploy again — the loop that matters

A lab that can provision once has not tested anything. The repeat loop is the
actual behaviour of a fleet: a node goes to a cluster, comes back, and must be
reusable without hand-holding.

```bash
./scripts/15-emulated-hosts.sh cycle emu-node02
```

That runs `provision → deprovision → provision` and waits on the BMH state at
every step. Verbatim from a recorded run (`emu-node01`, CirrOS qcow2):

```
==> provisioning emu-node01 from http://172.22.0.1:6180/images/cirros-0.6.2-x86_64-disk.img
18:19:24 provisioning
18:20:00 provisioned
==> deprovisioning emu-node01 (disk cleaning runs)
18:20:05 deprovisioning
18:21:26 available
==> provisioning emu-node01 ...
18:21:32 provisioning
18:22:07 provisioned
==> cycle complete: provisioned -> available -> provisioned
```

| Step | Measured | Notes |
|---|---|---|
| `available → provisioning` | ~5 s | power on, `InsertMedia`, UEFI boot of IPA |
| `provisioning → provisioned` | **36 s** | IPA writes the 21 MB qcow2 to `/dev/vda`, then reboots into it |
| `provisioned → deprovisioning` | 5 s | removing `spec.image` is the request |
| `deprovisioning → available` | **81 s** (1.5–5 min observed) | automatic cleaning; the variance is the disk state, not the code |
| second `provisioned` | **35 s** | same host, reused, no manual reset |

The interesting number is the deprovision one, and the interesting property is
that it varies: 81 s in the run above, close to 5 minutes in an earlier one on
the same host. Cleaning an empty disk is seconds; cleaning a disk that has had
an OS written to it depends on what is on it. On real hardware with a spinning
disk or a RAID controller in a foreign state it is longer and less predictable,
which is why a maintenance window sized from a single lab measurement is always
too short.

Proof the image actually booted — not just that Ironic reported success — is
the VM's serial console after the deploy:

![CirrOS login prompt on the deployed emulated host](images/emulated-provision-boot.png)

`emu-node03 login:` is the deployed qcow2 running from `/dev/vda`. The
`EXT4-fs (vda1)` line above it is the filesystem Ironic wrote.

Deploy your own image instead of the default small one:

```bash
IMAGE_URL=http://172.22.0.1:6180/images/ubuntu-24.04-v1.34.1.qcow2 \
IMAGE_CHECKSUM=sha256:... ./scripts/15-emulated-hosts.sh provision emu-node02
```

## Findings

- **BMO needs `redfish-virtualmedia+http://` for a plain-HTTP sushy.** The
  bare `redfish-virtualmedia://` scheme assumes TLS. `+http` is accepted by BMO
  and produces plain HTTP requests.
- **sushy's libvirt driver requires a storage pool named `default`.** Without
  it, `InsertMedia` fails with HTTP 500
  `Storage pool not found: no storage pool with matching name 'default'`, and
  BMO reports `inspection error`. `virsh pool-define-as default dir
  --target /var/lib/libvirt/images` fixes it. This is not documented in the
  sushy-tools README.
- **sushy connects through the read-only libvirt socket.** Mount both
  `libvirt-sock` and `libvirt-sock-ro` into the container, or every Redfish
  call fails with `Failed to connect socket to '...libvirt-sock-ro'`.
- **`runhttpd` needs `PROVISIONING_INTERFACE` too**, not just
  `PROVISIONING_IP`; without it the container waits forever for a device
  literally named `provisioning`.
- **Ironic's container has no default entrypoint.** `runironic` must be passed
  explicitly (`--entrypoint /bin/runironic`); otherwise the container starts
  `/bin/bash` and exits 0 with no logs.
- **`LISTEN_ALL_INTERFACES=true` is required** so Ironic's API listens on the
  docker gateway address as well as `172.22.0.1`. Otherwise BMO cannot reach it.
- **The default root device hint is `/dev/sda`.** Virtio disks are `/dev/vda`,
  so deploy fails with `No suitable device was found for deployment using these
  hints {'name': 's== /dev/sda'}`. Set
  `spec.rootDeviceHints.deviceName: /dev/vda`.
- **`status.hardware` uses the new field names**: `ramMebibytes` and `storage`
  (a list), not `ram`/`disks`. The older names are gone from BMO 0.14.
- **Virtio-blk exposes no serial or WWN to IPA** unless the domain disk has a
  `<serial>`. Even then IPA reports no WWN for virtio; use a SCSI disk if a WWN
  matters for `rootDeviceHints.wwn`. The script now writes
  `<serial>EMU-NODEXXDISK01</serial>` on each disk, but the three VMs used for
  the recorded run were created before that line existed, so the captured
  `status.hardware.storage` has no `serialNumber`. Unverified: that IPA surfaces
  a virtio `<serial>` as `serialNumber`.
- **The `BareMetalHost` image field is `format`; the `Metal3MachineTemplate` field is `diskFormat`.** Same concept, different name, different object. `kubectl` reports `Warning: unknown field "spec.image.diskFormat"` and silently drops it, which is how you get a deploy that ignores your intended image type. The `MachineTemplate` is the stricter of the two and fails at apply time.
- **Cleaning time depends on what is on the disk.** `deprovisioning → available` is seconds after inspection, and minutes (3–6 on this host) after a real deploy, because IPA is erasing a disk that has an OS on it. Any maintenance-window estimate taken from the fast path is wrong.
- **Deprovisioning a failed deploy can wedge.** Deleting a BMH that is in
  `deploy failed` left it stuck in `deprovisioning` / `powering off before
  delete` with the finalizer held. Ironic refuses to delete a node in
  `deploy failed` (HTTP 409); set `maintenance: true` first, then
  `DELETE /v1/nodes/<uuid>` returns 204. If you already removed the Ironic node,
  BMO can no longer power the host off and the BMH must have its finalizer
  dropped. Recovery is documented here rather than automated.

## Validated vs not validated

Validated live on 2026-12-13 (kind + BMO v0.14.3 + CAPM3 v1.14.3,
Ironic v39.0.1, sushy-tools `latest`, QEMU 10.2.1):

- 3 UEFI VMs defined and running on `virbr1` with fixed MACs.
- sushy-tools exposing all three domains as Redfish systems.
- BMH `registering → inspecting → available` with real inventory: CPU model and
  count, `ramMebibytes`, storage size, NIC MAC.
- Automated cleaning (`metadata`) executed by IPA between inspection and
  `available`.
- **A deploy that finishes**: `available → provisioning → provisioned` in ~50 s
  on three hosts, with the qcow2 written to `/dev/vda` through IPA.
- **The image boots.** The VM's serial console reaches a login prompt with
  `EXT4-fs (vda1)` mounted — screenshot in the deploy section above.
- **The repeat loop**: `provisioned → deprovisioning → available → provisioned`
  on the same host with no manual reset, driven by
  `./scripts/15-emulated-hosts.sh cycle`.

Not validated:

- UEFI secure boot, firmware settings, BIOS, RAID, firmware update — all absent
  under emulation by construction.
- Cleanup of a deployed disk under a realistic disk subsystem: the emulated disk
  is a sparse qcow2, so the 3–6 minute deprovision is a *lower* bound.
- More than three domains, or a second management cluster against the same
  sushy instance.
- A Kubernetes node image. The default deploy image is CirrOS because the point
  here is the disk-write-and-boot path, not the guest OS; point `IMAGE_URL` at a
  real node image to go further.
