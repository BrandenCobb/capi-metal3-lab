# capi-metal3-lab

[![validate](https://github.com/BrandenCobb/capi-metal3-lab/actions/workflows/validate.yaml/badge.svg)](https://github.com/BrandenCobb/capi-metal3-lab/actions/workflows/validate.yaml)
[![release](https://img.shields.io/github/v/release/BrandenCobb/capi-metal3-lab)](https://github.com/BrandenCobb/capi-metal3-lab/releases)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Kubernetes](https://img.shields.io/badge/kubernetes-v1.34-326CE5?logo=kubernetes&logoColor=white)](#versions-this-was-written-against)
[![Cluster API](https://img.shields.io/badge/cluster--api-v1.14-326CE5)](https://cluster-api.sigs.k8s.io)
[![Status](https://img.shields.io/badge/status-active%20lab-orange)](#project-status)

A hands-on lab for provisioning **bare-metal Kubernetes with Cluster API (CAPI) and Metal3** — written for people who already run Kubernetes and want the parts that hurt: BMC integration, provisioning networks, host lifecycle, and *upgrades without bricking a rack*.

---

## Check the claims yourself

Every claim in this repo has a command behind it. The contract, versions, and lint/secret checks are gated in CI on every push; the emulated lifecycle is a local proof you run yourself:

| Claim | Evidence | Verify |
|---|---|---|
| Emulated hosts provision, boot, and re-provision | 3 libvirt VMs as `BareMetalHost`s; qcow2 written to `/dev/vda`, booted to a login prompt, deprovisioned and deployed again | `make emu-cycle` |
| Every manifest is accepted by the provider APIs it targets | CI job `contract`: install the locked CRDs, server-dry-run all 5 manifests | `make contract` |
| The pinned provider set is current and compatible | CI job `versions`: GA + paired minors + manifest sha256, 30-day age gate | `make versions` |
| YAML, shell, and committed secrets are clean | CI job `lint` + `secrets` | `make validate` |

If a command here does not do what the table says, that is a bug worth an issue.

---

## Built for GPU fleets

Metal3 gets a node from a BMC to `provisioned`. It has no opinion about whether the GPUs on that node work, whether the InfiniBand rail is at full bandwidth, or whether a card is quietly retiring pages. On a GPU fleet those are the failures that cost money, so this repo ships the pieces Metal3 deliberately leaves to you:

```mermaid
flowchart LR
    H["BMH available<br/>labels: gpu-model, gpu-count, state=ready"] -->|hostSelector| M["Metal3Machine<br/>provision"]
    M --> N["Node joins<br/>taint: gpu.example.com/uncertified:NoSchedule"]
    N --> G["Validation gate Job<br/>GPU count · ECC/retired pages · DCGM diag r2<br/>NCCL all-reduce · 8 HCAs · topology"]
    G -->|pass| S["label validated=true<br/>remove taint → schedulable"]
    G -->|fail| Q["state=quarantined<br/>online=false → RMA, hostSelector cannot claim it"]
```

- **`cluster/gpu/gpu-machinedeployment.yaml`** — `Metal3MachineTemplate` whose `hostSelector` requires `gpu-model`, `gpu-count`, `state: ready` and a `rack` label; `MachineDeployment` that taints nodes on join (`propagation: OnInitialization`, the only value that lets the gate remove the taint permanently).
- **`cluster/gpu/validation-gate.yaml`** — the gate: fails on wrong GPU count, ECC disabled, pending retired pages, or uncorrected volatile errors; runs DCGM diagnostics and an NCCL all-reduce; labels and untaints the node only if every check passes.
- **`cluster/gpu/gpu-operator-values.yaml`** — GPU Operator values for a driver-in-image fleet (driver disabled in-cluster; device plugin, DCGM exporter with ServiceMonitor, NFD, MIG manager, fabric manager).
- **`scripts/30-register-hosts.sh` + `cluster/hosts.env.example`** — the inventory schema that makes the `hostSelector` resolvable: `state` (`ready|quarantined|maintenance`, validated), `rack`, `gpu-model`, `gpu-count` become `BareMetalHost` labels, so a quarantined host cannot be claimed by the next Machine.
- **`docs/11-gpu-datacenter-lifecycle.md`** — what Metal3 owns vs. what you own across intake → provision → validate → schedule → monitor → patch → repair → deprovision, and the five rules that cost real money when broken.

All of it passes `kubectl apply --dry-run=server` against the locked CAPI/CAPM3 v1beta2 CRDs in CI (`make contract`). The gate's checks need a real GPU node and are flagged unverified in `docs/11` — the objects are proven, the hardware assertions are not.

---

## Project status

This is an **active lab**, not a product and not a reference architecture.

It exists to answer a specific question honestly: *what does it actually take to go from a box with a BMC to a Kubernetes node, and to keep doing that safely at fleet scale?* The repo is the answer in progress — notes, scripts, and manifests that were executed and corrected rather than assembled from documentation.

What that means for you:

| | |
|---|---|
| **Stable** | The docs, the scripts, the version matrix, and the install/troubleshooting findings |
| **Active** | Anything touching Ironic configuration, emulated-hardware flows, and fleet rollout |
| **Not here yet** | Real-BMC end-to-end provisioning, an Ironic deployment, in-place OS upgrades |
| **Expect** | Breaking changes in `cluster/` between commits while the fleet work matures |

If you find a bug or a doc that doesn't match what you observed, open an issue with the versions you ran — that's the most useful contribution this repo can receive.

## Contents

- [Check the claims yourself](#check-the-claims-yourself)
- [Built for GPU fleets](#built-for-gpu-fleets)
- [Project status](#project-status)
- [What's in here](#whats-in-here)
- [Three paths through this lab](#three-paths-through-this-lab)
- [Verification status](#verification-status)
- [Findings worth reading even if you don't run this](#findings-worth-reading-even-if-you-dont-run-this)
- [Versions this was written against](#versions-this-was-written-against)
- [Quick start](#quick-start)
- [Conventions](#conventions)
- [Contributing](#contributing)
- [License](#license)

## What's in here

| Path | What it is |
|---|---|
| `docs/00-architecture.md` | Component map and the data flow from a `BareMetalHost` object to a booting node |
| `docs/01-prerequisites.md` | The unglamorous checklist (BMC, DHCP, DNS, NTP, certs) that decides whether this works |
| `docs/02-management-cluster.md` | Standing up a disposable management cluster with kind |
| `docs/03-metal3-install.md` | Ironic, BMO, CAPI and CAPM3 — in the order that actually works |
| `docs/04-register-hosts.md` | From a physical box with a MAC address to a `BareMetalHost` in `Available` |
| `docs/05-first-cluster.md` | Generating and provisioning the first workload cluster |
| `docs/06-upgrades.md` | Compatibility matrix, provider upgrades, Kubernetes skew, rollouts, rollback |
| `docs/07-troubleshooting.md` | Failure signature → root cause → fix, ordered by how often they bite |
| `docs/08-production-readiness.md` | What must be true before this touches production |
| `docs/09-fleet-clusterclass.md` | ClusterClass + managed topologies for a fleet of clusters |
| `docs/10-emulated-lab.md` | Path A: libvirt VMs registered as `BareMetalHost`s through sushy-tools |
| `docs/11-gpu-datacenter-lifecycle.md` | The loop around Metal3 — one table of "what Metal3 does / what you own", and the five rules that cost money when broken |
| `docs/12-version-policy.md` | Latest proven, never stale: GA + paired + digest-pinned, resolved at install, gated in CI |
| `scripts/` | Numbered shell scripts; each one is short enough to read before running |
| `cluster/` | Manifests: sample hosts, ClusterClass, example managed-topology Cluster |
| `cluster/gpu/` | GPU nodepool: `hostSelector` on `gpu-model`/`gpu-count`/`state`, Machine taint, hardened validation gate (ECC, retired pages, DCGM diag, NCCL, HCAs), GPU Operator values — server-dry-run clean against live v1beta2 CRDs |
| `.github/workflows/validate.yaml` | CI: yamllint, shellcheck, kubeconform, template render, committed-credential scan |

## Three paths through this lab

**Path A — emulated hardware (start here).** No BMC, no server. Run a management cluster on your laptop and register *VMs* as bare-metal hosts using `sushy-tools` as a Redfish endpoint. You get the full CAPI/Metal3 control flow — host inspection, provisioning, reboot, deprovision — without owning a Dell.

**Path B — real hardware.** Same manifests, real BMCs. `docs/01-prerequisites.md` is written for Path B and tells you which checks to run before you touch anything.

**Path C — a fleet you have to operate.** `docs/11-gpu-datacenter-lifecycle.md` is the part that isn't provisioning: intake and inventory, rail-optimized fabric, the validation gate Metal3 doesn't have, firmware and driver clocks, RMA, deprovisioning, and the fact that GPU HBM cannot be wiped.

Practise on A, then run B. The failure modes are the same; the consequences are not.

## Verification status

A lab guide that claims more than it delivered is worse than no guide, so this section is deliberately blunt.

**Validated live, on a kind management cluster:**

- `scripts/10-create-kind-mgmt.sh` → management cluster up
- `scripts/20-install-providers.sh` → cert-manager, BMO (including the `BareMetalHost` CRD), CAPI core, kubeadm and CAPM3 all `Running`
- **The provider-ordering trap, found and fixed** — `clusterctl init --infrastructure metal3` installs CAPM3 *only*; the `BareMetalHost` CRD is absent until BMO is applied separately, and CAPM3 crash-loops on `no matches for kind "BareMetalHost"`. See `docs/03-metal3-install.md`.
- `cluster/fleet/clusterclass.yaml` → **applied** to the live cluster after four rounds of schema fixes (v1beta2 `templateRef.apiVersion`, `matchResources`, `classRef.name`, no `image.format`, no empty `certSANs`)
- `cluster/fleet/example-cluster.yaml` → managed-topology `Cluster` validated with `kubectl apply --dry-run=server` against that ClusterClass
- `clusterctl generate cluster` renders the Metal3 workload template at the pinned versions
- **Path A (emulated hardware) runs the full lifecycle.** Three libvirt/QEMU UEFI VMs behind `sushy-tools` reach `available` with real IPA inventory (CPU, NIC MACs, virtio disk), then `provisioned` in ~50 s, and the deployed image **boots** — the serial console reaches a CirrOS login prompt with `EXT4-fs (vda1)` mounted (screenshot in `docs/10-emulated-lab.md`). `./scripts/15-emulated-hosts.sh cycle` then takes the same host `provisioned → deprovisioning → available → provisioned` with no manual reset; cleaning a deployed disk takes 3–6 minutes, which is the number that matters for a maintenance window.
- **`scripts/05-resolve-versions.sh` resolved the live proven set**: CAPI `v1.14.5`, CAPM3 `v1.14.3`, BMO `v0.14.3`, IPAM `v1.14.3`, IrSO `v0.13.0`, cert-manager `v1.21.3`, with release-manifest sha256 values. CAPI `v1.15.0` was rejected and recorded in `held_back` because Metal3 1.15 is still a release candidate.
- **`cluster/gpu/` is server-dry-run clean** against live CAPI/CAPM3 v1beta2 CRDs. Four schema traps were found and fixed in the process — see `docs/11-gpu-datacenter-lifecycle.md`.
- **`scripts/55-crd-contract.sh` passes end to end**: throwaway kind cluster, all five locked release manifests verified against their pinned sha256, providers installed in the documented order, and every manifest in `cluster/` accepted by the live API (`checked 5 manifests, failures: 0`). Getting it green exposed three more install traps — unresolved `${VAR:=default}` placeholders that crash the controller, `ClusterTopology`/`MachineTaintPropagation` feature gates that ship `false` in the raw manifests, and webhook Services with no endpoints while their CRDs are already `Established`. All three are now in `docs/03-metal3-install.md`, and CI runs the script.
- All YAML passes `yamllint`; all scripts pass `shellcheck`; the `versions` CI gate is green against the committed lock.

**Not validated here:**

- End-to-end provisioning against a real BMC (Path B)
- Ironic deployment and inspection/cleaning against physical disks — this repo deliberately does not vendor Ironic
- The GPU validation gate itself, and the GPU Operator values — they need a GPU node. The objects validate; the checks never ran.
- Multi-cluster fleet rollout under ClusterClass against real capacity
- The upgrade runbook in `docs/06-upgrades.md` — written from upstream documented behaviour, not executed here

Anything in `docs/` that depends on the above is flagged where it matters.

## Findings worth reading even if you don't run this

Five things in this repo cost real time to discover, and none of them are obvious from the upstream docs:

1. **`clusterctl init --infrastructure metal3` does not install a working Metal3.** CAPM3 installs and immediately crash-loops because the `BareMetalHost` CRD doesn't exist yet. BMO must be applied first. Every symptom surfaces as a healthy-looking namespace with a restarting pod.
2. **The generated `Metal3MachineTemplate` has no `hostSelector`.** Without one, CAPM3 binds machines to *any* available host — which works, quietly, on the wrong hardware.
3. **ClusterClass v1beta2 changed four shapes at once** (template refs take `apiVersion`, patch selectors use `matchResources`, clusters use `classRef.name`, and `Metal3MachineTemplate` uses `diskFormat` not `format`). All four fail at apply time, not at upgrade time.
4. **The supported CAPI/CAPM3 pairing is narrower than the version numbers suggest.** CAPI 1.15.0 pairs only with CAPM3 1.15.0-rc. CAPI 1.14.5 + CAPM3 1.14.3 is the GA pair; mixing across minors reconciles happily and leaves you without an upgrade path.

5. **Ironic's default root device hint will silently break the deploy.** It assumes `/dev/sda`; a libvirt virtio disk is `/dev/vda`. The error is `write_image ... No suitable device was found for deployment using these hints {'name': 's== /dev/sda'}`, and it arrives after the IPA ISO has booted, so it reads like a network or image problem. The hint belongs on the `BareMetalHost` — it is the only object that has the field.

## Versions this was written against

| Component | Version | Note |
|---|---|---|
| Cluster API | v1.14.5 | Pinned to the CAPM3-paired line |
| cluster-api-provider-metal3 (CAPM3) | v1.14.3 | Built against CAPI 1.14.4; 1.14.5 is in-window |
| baremetal-operator (BMO) | v0.14.3 | Ships the `BareMetalHost` CRD |
| IP Address Manager (IPAM) | v1.14.3 | Same minor as CAPM3 |
| Ironic Standalone Operator (IrSO) | v0.13.0 | Supported way to deploy Ironic |
| cert-manager | v1.21.3 | Installed before BMO |
| Kubernetes (workload) | v1.34.x | CAPM3 1.14 tested through 1.37 |

CAPI v1.15.0 exists but pairs with **CAPM3 v1.15.0-rc.0**, which is not GA. Running CAPI 1.15.0 alongside CAPM3 1.14.3 will reconcile — and is outside the supported matrix, with no documented upgrade path. Pin the pair.

Check `docs/06-upgrades.md` before pinning anything newer: CAPI's provider/contract versioning is the thing that breaks silently.

## Quick start

```bash
git clone https://github.com/BrandenCobb/capi-metal3-lab.git
cd capi-metal3-lab

make versions      # resolve the newest *proven* provider set, report drift
cp env/variables.example.env env/variables.env
$EDITOR env/variables.env

make check         # verify toolchain + provider availability (read-only)
make mgmt          # kind management cluster
make providers     # cert-manager, BMO, CAPI core, kubeadm, CAPM3
make hosts         # render BareMetalHost manifests (prompts before apply)
make cluster       # render workload cluster manifests (never applies)
make verify        # lab health report (read-only)
make validate      # yamllint + shellcheck + kubeconform
make teardown      # delete everything (prompts twice)
```

Every target that mutates a system is separate from every target that renders manifests. `make help` lists them all.

**Requirements:** `docker`, `kind`, `kubectl`, `clusterctl`, `yq`, `jq`. Optional for validation: `kubeconform`, `yamllint`, `shellcheck`, `envsubst`.

## Conventions

- **Numbered scripts, verb-first names.** `20-install-providers.sh` installs; `40-generate-cluster.sh` renders and never applies. Nothing hides behind a wrapper you can't read.
- **Rendered artefacts never live in git.** `rendered/` and `env/variables.env` are ignored because they contain credentials and kubeconfigs.
- **BMC passwords are placeholders in every committed file.** The CI job fails the build if a real-looking credential appears.
- **Versions are resolved, not hand-pinned.** `env/versions.lock.json` is the committed source of truth; scripts read `rendered/versions.env` generated from it by `scripts/05-resolve-versions.sh`.
- **Claims about Metal3 behaviour carry a version** — the project moves fast enough that an unqualified statement is wrong within a release.

## Contributing

Issues and corrections are welcome — especially "I ran this on hardware X and here's what broke," which is the one thing this repo can't generate for itself. See `CONTRIBUTING.md` for scope and what to include in a report. Security-relevant issues: see `SECURITY.md`.

## License

Apache-2.0. See [LICENSE](LICENSE).

---

Built and maintained by [Branden Cobb](https://github.com/BrandenCobb) — platform and infrastructure engineering, Kubernetes lifecycle, and the occasional bare-metal lab.
