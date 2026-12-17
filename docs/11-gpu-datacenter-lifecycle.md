# 11 — Owning the loop, not just the install

Provisioning is one step. The job is the loop around it, repeated for years:

```
intake → provision → validate → schedule → monitor → patch → repair → deprovision → intake
```

Metal3 owns **provision** and helps with **intake**, **repair**, and **deprovision**. Everything else is yours, and that is where the incidents live.

| Phase | Metal3 does | You own |
|---|---|---|
| Intake | `BareMetalHost` + labels, `status.hardware` after inspection | The asset record: rack position, serials, MACs, GPU count, owner. Labels are the only scheduler that binds a `Machine` to the right box |
| Provision | Writes the image, cleans disks, boots the node | The image (kernel + driver + CUDA baked in), the DHCP/image server, and the `bootMACAddress` decision |
| Validate | Nothing. `provisioned` means the bits landed | A gate: `nvidia-smi`, DCGM diag, one NCCL all-reduce, per-rail bandwidth. The node is labelled schedulable only if it passes |
| Schedule | Nothing | `nvidia.com/gpu`, MIG profiles, NUMA/GPU-NIC affinity, gang scheduling, and the fact that a PDB cannot model a 64-GPU training job |
| Monitor | Controller metrics | DCGM (Xid, ECC, retired pages), per-port fabric counters, BMC power/thermal, time-to-ready |
| Patch | Image change = machine replacement | Two clocks: firmware (BMC/BIOS/VBIOS/NIC, vendor tooling) and Kubernetes/driver (CAPI cadence). Never both on one node in one window |
| Repair | `online: false`, deprovision, re-enrol | Triage, quarantine label, RMA evidence bundle, and keeping the host out of `hostSelector` until it passes validation again |
| Deprovision | Disk cleaning during deprovision | The order (drain → release IPs/DNS/certs → deprovision → verify wipe → delete BMH → BMC reset → media disposition), and the evidence it happened |

## Five rules that cost real money when broken

1. **A provisioned GPU node is not a working GPU node.** GPUs fall off the bus, ECC faults, and rails run at half bandwidth while every other check passes. Gate scheduling on a validation job, not on BMH state.
2. **The driver/firmware matrix is the upgrade unit.** Kernel, driver, CUDA, `nvidia-fabricmanager`, VBIOS, BMC. Fabricmanager must match the driver exactly or the NVSwitch fabric will not come up. Write the matrix down per hardware type.
3. **The rail map is part of the host's identity.** If an InfiniBand cable moves to another leaf, the host is a different host — that change belongs in a commit, not in a hands-on fix at 2am.
4. **Never delete a BMH to reset a host.** It orphans the Ironic record and the same MAC then fails to re-enrol. `online: false` to park a host, deprovision to rebuild it.
5. **Deprovision in order, and be honest about media.** Ironic cleans the disks in the provisioning path; a second NVMe is untouched. GPU HBM has no secure-erase primitive — if the node held regulated data, the tray is destroyed and documented, not recycled.

## Where Metal3 stops, and that is fine

No GPU configuration, no fabric configuration, no firmware on most vendors, no attestation, no in-place OS upgrade, no power or capacity accounting. It is excellent at "many identical nodes, image-based, reconciled as Kubernetes objects", which is most GPU fleets. Rack-scale NVLink systems are a different problem and the vendor stack owns that layer.

## The GPU nodepool objects, and four traps that only the API server catches

`cluster/gpu/` contains the objects that express the decisions above: a `Metal3MachineTemplate` whose `hostSelector` requires `state: ready`, a `MachineDeployment` that taints nodes as they join, a validation gate that removes the taint, and the GPU Operator values for a driver-in-image fleet.

Four of those failed strict decoding against the live CAPI v1beta2 CRDs before they passed. None of them are visible to `yamllint` or `kubeconform`, which is why `scripts/55-crd-contract.sh` installs the locked CRDs and dry-runs every manifest server-side:

1. **`Metal3MachineTemplate` has no `rootDeviceHints`.** The field does not exist in v1beta2; hints live on the `BareMetalHost` (`spec.rootDeviceHints`), which is where the host inventory sets them. Anyone who "fixes the disk selection" in the template gets `unknown field` and learns nothing from the message.
2. **References take `apiGroup`, not `apiVersion`.** `bootstrap.configRef` and `infrastructureRef` require `apiGroup`, `kind` and `name` — all three, no defaults. The ClusterClass `templateRef` shape is different again, which is how you end up with two reference dialects in one repo.
3. **Node taints belong to the `Machine`, and need `propagation`.** `MachineDeployment.spec.template.spec.taints` with `propagation: OnInitialization`. `Always` makes CAPI re-add the taint that the validation gate removes, so the node never becomes schedulable and nothing logs an error.
4. **`failureDomain` is on the Machine template**, not the `MachineDeployment` spec — so a per-pool rack pin is a per-Machine field.

### Inventory schema (implemented)

`cluster/hosts.env` carries `STATE|RACK|GPU_MODEL|GPU_COUNT` after `ROOT_WWN` (the 8-field legacy form still works and defaults to `state: ready`). `scripts/30-register-hosts.sh` validates `state` (`ready|quarantined|maintenance`), MAC format, and GPU count, then emits them as `BareMetalHost` labels — `state`, `rack`, `gpu-model`, `gpu-count` — which are exactly what `cluster/gpu/gpu-machinedeployment.yaml`'s `hostSelector` matches. Quarantining a host is a label change, so no `Machine` can claim it while it is under repair.

## Do this in the lab, in this order
1. **Inventory schema** — done: `scripts/30-register-hosts.sh` + `cluster/hosts.env.example` carry `rack` and `state`, and `hostSelector` cannot claim `state: quarantined`.
2. **Validation gate** — taint → validate → label. On emulated hosts the job is a no-op; the state machine is the point.
3. **Deprovision order** — run the sequence, then deliberately delete a BMH first and watch the MAC conflict.
4. **Time-to-ready metric** — `available → Ready` as a percentile, so the metric exists before real hardware does.
