# 07 — Troubleshooting

Organised by **signature** — what you actually see — not by component. Find the symptom, then follow the causal chain.

The universal first command for anything stuck:

```bash
kubectl -n metal3 get bmh -o wide
kubectl -n metal3 get bmh <host> -o jsonpath='{.status.provisioning.state}{"  "}{.status.errorMessage}{"\n"}'
```

`status.errorMessage` is the controller's own explanation. Read it before theorising.

---

## 1. `Machine` stuck in `Provisioning`, host is `available`

**Cause:** the machine has no host. Almost always `hostSelector` matching nothing.

```bash
kubectl -n metal3 get metal3machine -o wide          # check PROVISIONER ID is empty
kubectl -n metal3 get bmh --show-labels              # what labels actually exist
kubectl -n metal3 get metal3machinetemplate <name> -o jsonpath='{.spec.template.spec.hostSelector}'
```

**Fix:** correct the selector, or label a host to match. Note the asymmetry: too-broad selectors *work* (and silently consume the wrong hardware), too-narrow selectors fail silently with no event on the BMH. Always check the `Metal3Machine`, not the `BareMetalHost`.

---

## 2. IP address exhaustion on the provisioning or bare-metal subnet

**Signature:** hosts register fine, inspection starts, then nodes fail to get an address; `kubeadm join` times out; upgrades fail because new machines can't obtain an IP and never join. Nothing in the BMH says "out of addresses".

**Cause:** the DHCP pool or subnet is full — often because deprovisioned hosts still hold leases, or because the pool was sized for steady state instead of steady state + one rolling upgrade worth of replacement machines.

**Diagnose:**
```bash
# provisioning network, if you control the DHCP server
kubectl -n baremetal-operator-system exec deploy/ironic-conductor -- ip addr
# from a working node, check for duplicate/conflicting leases
arp-scan --interface=<iface> --localnet | wc -l
```

**Fix, and the permanent one:**
- Shorten lease time on the provisioning pool — these are install-time addresses, they don't need 24h.
- Size the pool as `2 × max_concurrent_provisions + steady_state`, because a rolling upgrade holds the old and new node's address simultaneously.
- **Enforce a minimum subnet size at provisioning time.** If your automation creates subnets, put a floor in the code (`/24` minimum, refuse smaller) rather than a wiki note. The note doesn't survive the next engineer.

This is the same class of failure as cloud subnet CIDR exhaustion: you cannot resize a subnet after the fact, so the only real fix is prevention in the provisioning path. On AWS you'd add subnets, migrate, and delete — a multi-day change. On bare metal you usually just widen the DHCP range, which is why this bites harder in cloud-adjacent designs than in racks.

---

## 3. Host reboots into the installer months after provisioning

**Signature:** a healthy, long-running node suddenly PXE-boots and tries to reinstall, or hangs at "no bootable device".

**Cause:** the provisioning DHCP server is still answering on the bare-metal network with a PXE filename, and the node's lease expired (or it lost its boot order during a firmware update).

**Fix:**
- Bind DHCP to the provisioning interface only, or use `dhcp-ignore` for the bare-metal MACs.
- Set the installed node's boot order so local disk precedes network, and *verify it survived the install* — some BMCs reset boot order on power cycle.
- Never run a DHCP server with a `filename`/`next-server` on a segment that contains installed nodes.

---

## 4. Provisioning hangs at image write / "stuck at 12%"

**Signature:** BMH at `provisioning`, Ironic logs show deploy started, no progress for 10+ minutes.

**Cause, in order of likelihood:**
1. Virtual media over a slow BMC link (iDRAC7/iLO4). Sometimes genuinely 15 minutes.
2. Image server unreachable **from the host** (firewall, wrong route, DNS). Your laptop reaching it proves nothing.
3. Bad checksum → Ironic writes, verifies, retries. `image.checksum` not matching the actual file is silent until the very end.
4. Disk too small for the image, or the RAID volume isn't presented the way `rootDeviceHints` expects.

**Diagnose:**
```bash
kubectl -n baremetal-operator-system logs deploy/ironic-conductor --tail=100 | grep -i -E 'deploy|error|checksum'
# from the host's network segment (a scratch VM there is fine):
curl -I http://<image-server>/images/<image>.qcow2
```

**Fix:** verify checksum with `sha256sum` on the server, confirm `node.install.disk` in Ironic matches your intent (`ironic node-show <uuid> | grep -i disk`), and for old BMCs consider PXE instead of virtual media.

---

## 5. Inspection fails repeatedly; host never leaves `registering`

**Cause:** the IPA ramdisk boots but can't phone home to Ironic. Either it never booted (MAC mismatch, boot order) or it booted and has no route.

```bash
kubectl -n baremetal-operator-system exec deploy/ironic-conductor -- \
  ironic node-console node-<uuid> | tail -40
```

Look for: DHCP offer received? IPA started? "Failed to reach ironic-api"? A host that PXE-boots, gets no DHCP, and falls through to local disk looks *identical* in the BMH to one that never booted at all. Only the console log distinguishes them.

---

## 6. Cluster provisions, nodes stay `NotReady` forever

**Cause:** no CNI. This is not a Metal3 failure. The `Machine` is `Running`; the node object exists; kubelet is healthy; the node just has `NetworkUnavailable=True` and no pod network.

```bash
kubectl --kubeconfig rendered/lab-01.kubeconfig get nodes -o wide
kubectl --kubeconfig rendered/lab-01.kubeconfig describe node <n> | grep -A5 Conditions
```

**Fix:** install the CNI. If you already did and it's still NotReady, check the CNI's pod CIDR matches `KubeadmControlPlane.spec.kubeadmConfigSpec.clusterConfiguration.networking.podSubnet` — a mismatch is silent until pods fail to route.

---

## 7. Control-plane upgrade rolls one node and then stalls

**Signature:** `KubeadmControlPlane` shows `updatedReplicas: 1/3`, one machine `Deleting`, node `Ready,SchedulingDisabled` for 30+ minutes.

**Cause:** drain is blocked.

```bash
kubectl --kubeconfig rendered/lab-01.kubeconfig get pdb -A
kubectl --kubeconfig rendered/lab-01.kubeconfig get pods -A \
  --field-selector=status.phase!=Running,status.phase!=Succeeded
```

Usual suspects: a PDB with `minAvailable` equal to the current replica count, a `kube-system` DaemonSet with an empty update strategy (only on old manifests), a bare pod with no controller.

**Do not** delete the BMH or the Machine to force it. You'll end up with an etcd member that the surviving control plane still counts, and a quorum problem on a two-node remainder.

---

## 8. `clusterctl move` / pivot hangs

**Cause:** an object with an owner reference to something outside the moved set, or a CRD's storage version mismatch between source and destination. Also: `clusterctl move` will not move a cluster whose `Cluster` has `spec.paused: true` — it pauses and never unpauses.

```bash
kubectl -n metal3 get cluster lab-01 -o jsonpath='{.spec.paused}'
```

Set it back to `false` on both sides and re-run.

---

## 9. Ironic and BMO disagree about the world

**Signature:** BMH says `provisioned`, Ironic says `node not found` (or vice versa), and reconcile loops with no progress.

This happens when the Ironic database was restored from a backup older than the BMH objects, or an Ironic pod lost its DB volume.

**Recovery, least destructive first:**
1. Annotate the BMH to trigger a re-registration: `kubectl -n metal3 annotate bmh <host> metal3.io/reconcile=manual --overwrite`
2. If Ironic has no record at all, let BMO recreate it — it will register a new Ironic node from the BMH spec, which means **re-inspection** and a power cycle. Only safe if the host isn't running a live node.
3. On a running production node: stop, escalate, and restore the DB. Do not let BMO re-register a node that's serving traffic — it will take the host offline.

---

## 10. Certificates

| Signature | Cause | Fix |
|---|---|---|
| `x509: certificate signed by unknown authority` on apply | cert-manager installed after CAPM3 | reinstall providers in order (`03-metal3-install.md`) |
| Ironic API TLS failure from BMO | self-signed CA not in the `ironic` secret | set `IRONIC_CACERT_FILE`, restart BMO |
| kubeadm join fails after a cert rotation | API server cert doesn't include the endpoint you're using | check `controlPlaneEndpoint` matches a SAN |
| Node certs expire and nodes go `NotReady` after a year | kubelet cert rotation disabled | verify `rotateCertificates: true` in the kubelet config |

The cluster-wide TLS outage class of bug — one malformed certificate taking the whole cluster offline — is worth designing against rather than debugging: validate certificates **in the template render**, so a bad cert fails the render and never reaches the cluster. See `08-production-readiness.md`.

---

## Debugging ladder (when nothing above fits)

Work outward, one layer at a time, and never skip a rung:

1. `BMH.status.provisioning.state` + `errorMessage`
2. `kubectl -n metal3 describe metal3machine <m>` — conditions and events
3. `kubectl -n metal3 describe machine <m>` — CAPI's view
4. `ironic node-show` — Ironic's view (powers, boot device, last error)
5. `ironic node-console` — the host's actual output
6. BMC Redfish directly — is the host even powered on, and what does its own log say
7. `ssh` to the BMC / physical console

Stop at the first rung that contradicts the one above it. The contradiction *is* the bug.
