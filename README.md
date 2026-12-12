# capi-metal3-lab

A hands-on lab for provisioning **bare-metal Kubernetes with Cluster API (CAPI) and Metal3**, written for people who already run Kubernetes and want the parts that hurt: BMC integration, provisioning networks, host lifecycle, and *upgrades without bricking a rack*.

This is a working lab, not a reference architecture copy-paste. Every command here is meant to be typed, and every failure mode in `docs/07-troubleshooting.md` is one that actually happens.

---

## What's in here

| Path | What it is |
|---|---|
| `docs/00-architecture.md` | Component map and the data flow from a `BareMetalHost` object to a booting node |
| `docs/01-prerequisites.md` | The unglamorous checklist (BMC, DHCP, DNS, NTP, certs) that decides whether this works |
| `docs/02-management-cluster.md` | Standing up a disposable management cluster with kind |
| `docs/03-metal3-install.md` | Installing Ironic + BMO + CAPM3 via clusterctl |
| `docs/04-register-hosts.md` | From a physical box with a MAC address to a `BareMetalHost` in `Available` |
| `docs/05-first-cluster.md` | Generating and provisioning the first workload cluster |
| `docs/06-upgrades.md` | Provider upgrades, Kubernetes version skew, machine rollouts, rollback |
| `docs/07-troubleshooting.md` | Failure signatures → root cause → fix, ordered by how often they bite |
| `docs/08-production-readiness.md` | What must be true before this touches production |
| `docs/09-fleet-clusterclass.md` | ClusterClass + managed topologies for a fleet of clusters |
| `scripts/` | Numbered, idempotent-where-possible shell scripts; each one is safe to read before running |
| `cluster/` | Manifests: Metal3 install config, sample BMHs, ClusterClass |
| `.github/workflows/validate.yaml` | CI gate: yamllint, kubeconform, shellcheck |

## Two paths through this lab

**Path A — emulated hardware (start here).** No BMC, no server. You run a management cluster on your laptop and register *VMs* as bare-metal hosts using `sushy-tools` as a Redfish endpoint. You get the full CAPI/Metal3 control flow — host inspection, provisioning, reboot, deprovision — without owning a Dell.

**Path B — real hardware.** Same manifests, real BMCs. `docs/01-prerequisites.md` is written for Path B and tells you which checks to run before you touch anything.

Practise on A, then run B. The failure modes are the same; the consequences are not.

---

## Verification status

Being precise about this, because a lab guide that claims more than it delivered is worse than no guide.

**Validated live, on a kind management cluster, during the writing of this repo:**
- `scripts/10-create-kind-mgmt.sh` → management cluster up
- `scripts/20-install-providers.sh` → cert-manager, BMO (incl. `BareMetalHost` CRD), CAPI core, kubeadm, CAPM3 all `Running`
- **CAPM3 crash-loop documented and fixed**: `clusterctl init --infrastructure metal3` installs CAPM3 only — the `BareMetalHost` CRD is absent until BMO is applied separately (`no matches for kind "BareMetalHost"`). See `docs/03-metal3-install.md`.
- `cluster/fleet/clusterclass.yaml` → **applied successfully** to the live cluster after four rounds of schema fixes (v1beta2 `templateRef.apiVersion`, `matchResources`, `classRef`, no `image.format`, no empty `certSANs`)
- `cluster/fleet/example-cluster.yaml` → managed-topology `Cluster` validated with `kubectl apply --dry-run=server` against that ClusterClass
- `clusterctl generate cluster` renders the Metal3 workload template at the pinned versions
- All YAML passes `yamllint`; shell scripts pass `shellcheck`

**NOT validated here (needs hardware or a VM host with libvirt):**
- End-to-end provisioning against a real BMC (Path B)
- Ironic deployment and inspection/cleaning against physical disks — this repo deliberately does not vendor an Ironic deployment (see `docs/03-metal3-install.md`)
- Multi-cluster fleet rollout under ClusterClass with real capacity
- The upgrade runbook in `docs/06-upgrades.md` — written from upstream documented behaviour, not executed here

Anything in `docs/` that depends on the above is flagged where it matters.


## Versions this was written against

| Component | Version | Note |
|---|---|---|
| Cluster API | v1.14.5 | Pinned to the CAPM3-paired line |
| cluster-api-provider-metal3 (CAPM3) | v1.14.3 | Built against CAPI 1.14.4; 1.14.5 is in-window |
| baremetal-operator (BMO) | v0.14.3 | Ships the BareMetalHost CRD |
| Ironic Standalone Operator (IrSO) | v0.12.0 | Supported way to deploy Ironic |
| Kubernetes (workload) | v1.34.x | CAPM3 1.14 tested through 1.37 |

CAPI v1.15.0 exists but pairs with **CAPM3 v1.15.0-rc.0**, which is not GA. Running CAPI 1.15.0
alongside CAPM3 1.14.3 will reconcile — and is outside the supported matrix, with no documented
upgrade path. Pin the pair.

Check `docs/06-upgrades.md` before pinning anything newer — CAPI's provider/contract versioning is the thing that breaks silently.

## Quick start

```bash
cp env/variables.example.env env/variables.env
$EDITOR env/variables.env

make check          # validate prereqs + tooling on this machine
make mgmt           # kind management cluster
make providers      # cert-manager + CAPI core + kubeadm + CAPM3
make hosts          # render BMH manifests (does not apply)
make cluster        # render workload cluster manifests (does not apply)
make validate       # yamllint + kubeconform + shellcheck
make teardown       # delete everything
```

Every target that mutates a system is separate from every target that renders manifests. Read before you apply.

## License

Apache-2.0. See `LICENSE`.
