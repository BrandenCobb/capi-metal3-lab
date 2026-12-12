# 00 — Architecture

```mermaid
flowchart TB
    subgraph MGMT["Management cluster (kind / k3s / kubeadm)"]
        CAPI["CAPI core<br/>Cluster · Machine · MachineDeployment · KCP"]
        CAPM3["CAPM3<br/>Metal3Cluster · Metal3Machine<br/>Metal3MachineTemplate · Metal3DataTemplate"]
        BMO["Bare Metal Operator<br/>BareMetalHost state machine"]
        IRONIC["Ironic<br/>api · conductor · image cache"]
        IMG[("Image server<br/>raw / qcow2 + checksums")]
    end

    BMC["BMC<br/>Redfish / IPMI"]
    HOST["Bare-metal host<br/>inspect → clean → write image → boot"]

    CAPI -- "Machine / bootstrap data" --> CAPM3
    CAPM3 -- "Metal3Machine → host assignment" --> BMO
    BMO -- "power · boot device · media" --> BMC
    BMC -- "PXE / virtual media" --> HOST
    BMO -- "node create / deploy" --> IRONIC
    IRONIC -- "IPA ramdisk, image write" --> HOST
    IMG -- "HTTP image + checksum" --> IRONIC
```

If the diagram doesn't render, you're reading a raw checkout rather than GitHub — the ASCII map below says the same thing.

## The three actors

```
┌──────────────────────────────────────────────────────────────────┐
│ Management cluster (kind, k3s, or a real cluster)                │
│                                                                  │
│  CAPI core:       Cluster, Machine, MachineDeployment, KCP       │
│  CAPM3:           Metal3Cluster, Metal3Machine,                  │
│                   Metal3MachineTemplate, Metal3DataTemplate       │
│  BMO:             BareMetalHost  ←→  BMC (Redfish / IPMI)        │
│  Ironic:          ironic-api, ironic-conductor, ironic-inspector  │
│                   ├── DHCP + TFTP (netboot)                      │
│                   └── virtual media (no DHCP/TFTP needed)        │
└──────────────────────────────────────────────────────────────────┘
                              │
                              ▼  PXE or virtual media boot
┌──────────────────────────────────────────────────────────────────┐
│ Bare-metal host → inspect → clean → provision → boot → node      │
└──────────────────────────────────────────────────────────────────┘
```

**Cluster API** owns the *desired state* of clusters and machines. It does not know what a BMC is.

**CAPM3** (cluster-api-provider-metal3) is the infrastructure provider: it turns a `Machine` into a `Metal3Machine`, which references a `BareMetalHost`. It's the translation layer between CAPI's abstract machine and one physical box.

**BMO** (baremetal-operator) is the only component that talks to hardware. It owns the `BareMetalHost` state machine and drives the BMC over Redfish or IPMI. It also manages Ironic deployments by creating `Deployment`/`BareMetalHost`-derived Ironic objects.

**Ironic** does the actual work: inspect the hardware, clean the disks, write the image, set the boot device, power cycle.

## The BareMetalHost state machine

This is the mental model that makes Metal3 stop feeling like magic. `status.provisioning.state` moves through:

```
        ┌──────────┐
        │  (none)  │  ← BMH created, no power info yet
        └────┬─────┘
             ▼
     ┌───────────────┐
     │  registering  │  ← BMO reading power/MAC state from BMC
     └───────┬───────┘
             ▼
     ┌───────────────┐        spec.online=false
     │   available   │◄──────────────────────┐
     └───────┬───────┘                       │
             │ CAPM3 claims it               │
             ▼                               │
     ┌───────────────┐                       │
     │  provisioning │  ← inspect, clean,    │
     └───────┬───────┘    write image, boot  │
             ▼                               │
     ┌───────────────┐                       │
     │  provisioned  │───────────────────────┘
     └───────────────┘    deprovision
```

Debugging rule: **if a host is stuck, look at `status.provisioning.state` and `status.errorMessage` first**, before you look at the `Machine`. The `Machine` is downstream of the host, always.

## What gets created when you ask for a cluster

You apply a `Cluster` + `KubeadmControlPlane` + `MachineDeployment` (+ Metal3 templates). Then:

1. **CAPI core** creates `Machine` objects and renders bootstrap data (`KubeadmConfig`) into Secrets.
2. **KCP** creates control-plane `Machine`s and a `KubeadmConfigTemplate`-driven set.
3. **CAPM3** creates one `Metal3Machine` per `Machine`, plus `Metal3Data` objects that render per-host network config (netplan, if using `Metal3DataTemplate`).
4. **CAPM3** matches each `Metal3Machine` to a free `BareMetalHost` via `hostSelector` on the `Metal3MachineTemplate`, and annotates the BMH as consumed.
5. **BMO** sets `spec.image` on the BMH from the `Metal3Machine`'s image URL/checksum and drives remediation.
6. **Ironic** boots the host, writes the image, reboots it into the installed OS.
7. The node runs `kubeadm join`, kubelet registers, CNI comes up, `Machine` goes `Running`.

If any of 3–7 stalls, the symptom is identical: `Machine` stuck in `Provisioning`. The discriminator is always the BMH state and the Ironic logs.

## Boot methods: pick deliberately

| Method | Needs DHCP+TFTP on a provisioning net | Works on locked-down hardware | Notes |
|---|---|---|---|
| `redfish-virtualmedia` | No | Usually | **Default choice.** BMC mounts an ISO over HTTP. No PXE, no TFTP, no L2 adjacency to the provisioning network. |
| `ipxe` / `pxe` | Yes | Sometimes | Fast, but requires DHCP and a flat-ish provisioning network reachable from Ironic. |
| `uefi` HTTP boot | DHCP (no TFTP) | Often disabled | Vendor support varies. |

Virtual media costs you a slow ISO mount on older BMCs (Dell iDRAC7/iLO4 can take 10+ minutes) but removes an entire class of network failures. Start there.

## Networking: the two-network problem

You need to think about **two** networks and keep them separate:

1. **Provisioning network** — Ironic ↔ host during install. Can be isolated, no route to anything.
2. **Bare-metal network** — the host's real network, where the Kubernetes API endpoint, node IPs, and CNI live.

If you use virtual media, network (1) can be a flat L2 segment Ironic and the BMCs share, or omitted entirely if you're happy with Ironic reaching the BMCs and the hosts' NICs from the bare-metal network.

If you use PXE, network (1) must have DHCP with `next-server` pointing at Ironic, and Ironic must be on the same L2 or have a DHCP relay.

**Common architecture mistake:** letting the provisioning DHCP answer on the bare-metal network with a short lease and a PXE filename. You then get nodes that reboot into the installer months later when their lease expires. Use `dhcp-ignore` on the provisioning range or bind DHCP to one interface.

## Where the state lives

| State | Lives in | Loss means |
|---|---|---|
| Cluster/machine desired state | Management cluster etcd | Rebuild from git |
| Host ↔ machine binding | `BareMetalHost` annotations + `Metal3Machine` owner refs | Hosts appear `Available` while machines think they're provisioned — **do not** delete BMHs casually |
| Ironic node records | Ironic DB (MariaDB or SQLite in dev) | Ironic sees hosts as unknown; BMO recreates from BMH on reconcile |
| Boot images | HTTP server (usually `ironic-ipa-downloader` + a simple httpd) | Provisioning fails at image write |

Back up the management cluster etcd and the Ironic DB together. Restoring one without the other gives you hosts that BMO and Ironic disagree about, which is the worst state to be in.
