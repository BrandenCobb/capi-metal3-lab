# 01 — Prerequisites

Most Metal3 deployments fail here, not in Kubernetes. Work down this list in order and do not skip a row because your hardware "probably" does it.

## 1. Hardware and BMC

| Requirement | Why it matters | How to check |
|---|---|---|
| Out-of-band management (BMC) reachable from the management cluster | BMO drives everything through it: power, boot device, media | `curl -k https://<bmc>/redfish/v1` returns JSON |
| Redfish (preferred) or IPMI | Redfish virtual media is the path of least resistance | `curl -k -u user:pass https://<bmc>/redfish/v1/Systems` |
| **Virtual media support** (if using `redfish-virtualmedia`) | Removes DHCP/TFTP from the design | `.../Systems/1/VirtualMedia/CD` exists and `Inserted: true` works |
| BMC account with power + media rights | Half-permissioned accounts fail at the *last* step of provisioning | Test insert/eject + power on/off |
| UEFI boot mode | PXE/HTTP boot in legacy BIOS is inconsistent across vendors | Set explicitly, don't inherit "auto" |
| Firmware that isn't from 2016 | Old iDRAC/iLO Redfish implementations are badly non-conformant | Check vendor release notes for Redfish 1.x fixes |

Record for every host:

```
name, bmc_ip, bmc_user, bmc_pass, boot_mac, provisioning_mac (if separate), disk (root device hint)
```

The `boot_mac` is the NIC the firmware will PXE/media-boot from — usually the first onboard port, **not** the one in your bond, and it changes if you change boot order. Get this wrong and Ironic inspects the wrong NIC forever.

## 2. Disk and RAID

- Configure RAID **before** registering the host. Metal3 will happily install onto whatever single disk the BMC presents and you'll discover the redundancy problem later.
- Use `rootDeviceHints` in the BMH (below) so Ironic writes to the right device. Without it, it picks the first disk it finds.
- Enable `automatedCleaningMode: metadata` at minimum. `disabled` means reinstalls inherit the previous OS's disk state, including its `kubelet` certs and `machine-id`.

```yaml
rootDeviceHints:
  deviceName: /dev/sda        # or: wwn: "0x5002538e40a22954"
  rotational: false           # SSRaid/NVMe only
  minSizeGigabytes: 200
```

Prefer `wwn` over `deviceName`. Device names shuffle with controller enumeration; WWNs don't.

## 3. Networking

### If you use virtual media (recommended)
- Ironic must reach the BMCs (usually the management network) and the hosts' provisioning NIC.
- The hosts must reach Ironic's HTTP image server during install.
- No DHCP, no TFTP. This is why it's recommended.

### If you use PXE
You need all of:
- A **provisioning network** with DHCP controlled by Ironic (`ironic-ipxe`/`ironic-dnsmasq` or your own with `next-server`).
- `next-server` = Ironic's IP, `filename` = `ironic-ipxe.kpxe` or `undionly.kpxe` per architecture.
- **No other DHCP server answering on that L2 segment.** Two DHCP servers is the single most common cause of hosts that boot the wrong thing 40% of the time.
- Ironic and the hosts L2-adjacent, or a DHCP relay configured.
- TFTP reachable (UDP 69) and a tftp server serving Ironic's boot files.

### Bare-metal (real) network
- Node IPs, API endpoint VIP/name resolvable from the management cluster **and** from the hosts.
- The workload cluster's `controlPlaneEndpoint` must resolve and be routable before the first control-plane node boots, or `kubeadm join` hangs at the health check and you'll blame Metal3.
- Reverse DNS for node IPs if anything in your stack cares (kubeadm doesn't, but your monitoring and certs will).

## 4. DNS

| Name | Resolves to | From where |
|---|---|---|
| `api.<cluster>.<domain>` (or a VIP) | Control-plane endpoint | Management cluster + all nodes |
| `*.apps.<cluster>.<domain>` | Ingress VIP (if used) | Clients |

`controlPlaneEndpoint` in the `Cluster` object must match the certificate kubeadm generates. If you use a VIP and forget to add the VIP's name, you get a cluster that works until a noble client validates TLS.

## 5. NTP

Skewed clocks break TLS, etcd leader election, and BMC certificate validation. Point BMCs, Ironic, the management cluster, and all nodes at the same NTP source. Check the BMCs separately — they drift and nobody notices until a cert check fails.

## 6. Certificates and TLS

- Ironic serving HTTPS with self-signed certs requires BMO to trust them (`IRONIC_CACERT_FILE` / the `ironic` secret).
- Any registry or HTTP image server must be reachable **from the host during install**, not just from the cluster. `curl` from your laptop proves nothing.
- If you push images from a private registry, the host needs the CA too, or the image pull fails after a successful boot and looks like a Kubernetes bug.

## 7. Images

You need, per Kubernetes version:

| Artifact | Example | Note |
|---|---|---|
| Node OS image | `ubuntu-24.04-<k8s>.qcow2` or raw | Must have your container runtime, kubelet, and a guest agent for the platform |
| Checksum | `sha256:...` | `image.checksum` — pin it, `image.checksumType: sha256` |
| Checksum URL vs literal | BMO accepts both | Literal is more reliable; a bad checksum URL fails after the write |

Image size matters more than you think: a 4 GB image over 1 GbE to a host on the bare-metal network is ~35 seconds of transfer, but on an old BMC-mapped virtual CD it can be 15 minutes of "why is it stuck at 12%".

## 8. Tooling on the machine running this lab

```bash
make check
```

which verifies: `docker`, `kind`, `kubectl`, `clusterctl`, `yq`, `kubeconform`, `yamllint`, `shellcheck`, plus that `clusterctl` can resolve the Metal3 provider.

## 9. Capacity planning sanity

| Resource | Rule of thumb |
|---|---|
| Management cluster | 3 control-plane nodes + 2 workers if it's production (it's the thing you can't lose) |
| Ironic conductor | One per ~50 hosts being provisioned concurrently; one conductor can't parallelise image writes |
| Image HTTP server | Local to the rack, or you'll saturate a WAN link during a fleet rebuild |
| IP space | One IP per host, per network, **plus** spare capacity — see the subnet-exhaustion trap in `07-troubleshooting.md` |

## Pre-flight checklist

Print this. Tick it. Do not proceed with an unticked row.

- [ ] Every BMC answers `/redfish/v1` from the management cluster's network
- [ ] Every BMC has power, media-insert, and media-eject rights confirmed by actual test
- [ ] Boot MAC recorded per host, verified against the firmware's boot order
- [ ] UEFI mode set; boot order puts the NIC or virtual CD first
- [ ] RAID configured and the root device identified by WWN
- [ ] `controlPlaneEndpoint` DNS resolves from the management cluster **and** a host's would-be network
- [ ] No competing DHCP server on the provisioning L2 (if PXE)
- [ ] NTP reachable from BMCs and hosts
- [ ] Node image + checksum pinned and reachable by HTTP from the host network
- [ ] Enough IPs in every subnet, with headroom
