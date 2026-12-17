# 04 — Register bare-metal hosts

A `BareMetalHost` (BMH) is the handshake between you and BMO: it says "this physical box exists, here's how to reach its BMC, it boots from this MAC, it has this much disk". Nothing else in Metal3 can happen until a host reaches `state: available`.

## The object

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: node01-bmc
  namespace: metal3
type: Opaque
stringData:
  username: <bmc-user>
  password: <bmc-pass>
---
apiVersion: metal3.io/v1alpha1
kind: BareMetalHost
metadata:
  name: node01
  namespace: metal3
  labels:
    # your own labels — these are what the Metal3MachineTemplate selects on
    role: control-plane
    rack: r12
    cluster: lab-01
spec:
  online: true
  bootMACAddress: "aa:bb:cc:dd:ee:01"
  bootMode: UEFI
  automatedCleaningMode: metadata
  bmc:
    address: redfish-virtualmedia://<bmc-ip>/redfish/v1/Systems/1
    credentialsName: node01-bmc
  rootDeviceHints:
    wwn: "0x5002538e40a22954"
  description: "Dell R6515, 8c/64G, 2x960 SSD RAID1"
```

Field notes:

| Field | Don't get this wrong because |
|---|---|
| `bootMACAddress` | The MAC of the NIC the **firmware** boots from. A bond/VLAN MAC won't work. |
| `bmc.address` | Scheme selects the driver. `redfish-virtualmedia://` requires the BMC to support virtual CD insert. `ipmi://` needs an older IPMI-enabled BMC. |
| `automatedCleaningMode` | `metadata` wipes partition table + disk signatures. `disabled` means the next install sees the old OS. |
| `rootDeviceHints` | Without it, Ironic picks a disk — sometimes the wrong one on a box with local boot drives. |
| `online` | `false` parks the host without deleting it. This is how you drain a host out of the fleet. |

## Credentials: one secret per host

Do not share a single `bmc` secret across hosts. Rotation, offboarding, and per-vendor accounts all break the shared model, and a leaked shared secret takes down your entire fleet's management plane.

Generate the secrets with `sops`/`sealed-secrets`, not plain YAML in git. The examples here use a template that is rendered locally and never committed with real values.

## Apply

```bash
./scripts/30-register-hosts.sh          # renders from env/variables.env, then applies
kubectl apply -f /tmp/rendered/hosts.yaml
```

## Watch it come up

```bash
kubectl -n metal3 get bmh
# NAME     STATE         CONSUMER   ONLINE   ERROR
# node01   registering              true
# node01   inspecting               true
# node01   preparing                true
# node01   available                true
```

`available` is the goal. Registration → inspection → preparing → available typically takes 2–10 minutes per host on modern hardware, longer on old BMCs with slow virtual media.

Under the hood, BMO: reads the BMC's power state, validates the boot MAC matches a NIC, boots the host into the IPA ramdisk, runs inspection (CPU, RAM, disks, NICs), then optionally cleans the root disk.

## Debug the three things that actually fail

**1. `registration error: failed to get bmc` / 401 / timeout**
```bash
kubectl -n metal3 describe bmh node01 | tail -20
kubectl -n baremetal-operator-system logs deploy/baremetal-operator-controller-manager | grep -i node01 | tail -20
```
Order to check: BMC reachable from the BMO pod network → credentials correct → BMC account not locked (repeated bad auth trips vendor lockouts for 15+ minutes on some iDRACs) → Redfish version supported.

Test from inside the cluster, because your laptop's route to the BMC means nothing:
```bash
kubectl -n baremetal-operator-system run -it --rm curl --image=curlimages/curl --restart=Never -- \
  curl -k -u user:pass https://<bmc-ip>/redfish/v1/Systems
```

**2. `inspection error` / host boots nothing**
- `bootMACAddress` doesn't match the NIC the firmware booted → host netboots forever or falls through to local disk.
- Virtual media insert failed on an old BMC → check `VirtualMedia` state in Redfish; eject, retry.
- DHCP is answering from the wrong server (PXE mode) → host gets an IP but never the IPA image.

**3. Stuck at `preparing` / cleaning never finishes**
Cleaning is Ironic running blkdiscard/sgdisk on the root device. A hung disk or a hardware RAID controller in "foreign config" state blocks it. Look at:
```bash
kubectl -n baremetal-operator-system logs deploy/ironic-conductor | grep -i -E 'clean|node01'
```
If it's genuinely wedged: set `spec.automatedCleaningMode: disabled` **temporarily**, let it go `available`, then investigate the disk before trusting the host.

## Emulated hosts (Path A)

No hardware? Use `sushy-tools` as a Redfish endpoint in front of libvirt VMs. Each VM becomes a BMH with `bootMACAddress` set to the VM's NIC MAC and `bmc.address` pointing at `sushy-tools` with `?uuid=<domain-uuid>`:

```yaml
bmc:
  address: redfish-virtualmedia://sushy-tools.default.svc:8000/redfish/v1/Systems/<vm-uuid>
```

The state machine, inspection, cleaning and deploy all behave the same. This is how upstream CI tests Metal3 without owning servers.

## Host inventory hygiene

| Practice | Why |
|---|---|
| Label hosts with `role`, `rack`, `cluster`, `state`, and `gpu-model`/`gpu-count` | `hostSelector` is how CAPM3 picks hosts; labels are your only real scheduler |
| Keep `state` in `ready \| quarantined \| maintenance` | `hostSelector` requires `state: ready`, so parking a host is one label edit — and the script rejects typos rather than leaving a host silently unselectable |
| Keep a `description` with hardware specs | Six months later you will not remember which box is which |
| Never delete a BMH to "reset" a host | It orphans Ironic state and can leave a node running an OS no cluster owns. Use `online: false` or `clusterctl` + BMH deprovision. |
| One namespace per cluster (or strict label discipline) | Metal3 defaults to `metal3`; multi-tenant hosts in one namespace without labels is how you provision the wrong cluster onto the wrong rack |

Next: `05-first-cluster.md`.
