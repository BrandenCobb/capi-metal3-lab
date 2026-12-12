# capi-metal3-lab

[![validate](https://github.com/BrandenCobb/capi-metal3-lab/actions/workflows/validate.yaml/badge.svg)](https://github.com/BrandenCobb/capi-metal3-lab/actions/workflows/validate.yaml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![Kubernetes](https://img.shields.io/badge/kubernetes-v1.34-326CE5?logo=kubernetes&logoColor=white)](#versions-this-was-written-against)
[![Cluster API](https://img.shields.io/badge/cluster--api-v1.14-326CE5)](https://cluster-api.sigs.k8s.io)
[![Status](https://img.shields.io/badge/status-active%20lab-orange)](#project-status)

A hands-on lab for provisioning **bare-metal Kubernetes with Cluster API (CAPI) and Metal3** — written for people who already run Kubernetes and want the parts that hurt: BMC integration, provisioning networks, host lifecycle, and *upgrades without bricking a rack*.

> **Every command in here was typed.** The failure modes in `docs/07-troubleshooting.md` are ones this repo's author hit personally, including a provider-install ordering trap that produces no useful error message anywhere in the Kubernetes API.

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

- [Project status](#project-status)
- [What's in here](#whats-in-here)
- [Two paths through this lab](#two-paths-through-this-lab)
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
| `scripts/` | Numbered shell scripts; each one is short enough to read before running |
| `cluster/` | Manifests: sample hosts, ClusterClass, example managed-topology Cluster |
| `.github/workflows/validate.yaml` | CI: yamllint, shellcheck, kubeconform, template render, committed-credential scan |

## Two paths through this lab

**Path A — emulated hardware (start here).** No BMC, no server. Run a management cluster on your laptop and register *VMs* as bare-metal hosts using `sushy-tools` as a Redfish endpoint. You get the full CAPI/Metal3 control flow — host inspection, provisioning, reboot, deprovision — without owning a Dell.

**Path B — real hardware.** Same manifests, real BMCs. `docs/01-prerequisites.md` is written for Path B and tells you which checks to run before you touch anything.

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
- All YAML passes `yamllint`; all scripts pass `shellcheck`; CI is green

**Not validated here** (needs hardware, or a host with libvirt):

- End-to-end provisioning against a real BMC (Path B)
- Ironic deployment and inspection/cleaning against physical disks — this repo deliberately does not vendor Ironic
- Multi-cluster fleet rollout under ClusterClass against real capacity
- The upgrade runbook in `docs/06-upgrades.md` — written from upstream documented behaviour, not executed here

Anything in `docs/` that depends on the above is flagged where it matters.

## Findings worth reading even if you don't run this

Four things in this repo cost real time to discover, and none of them are obvious from the upstream docs:

1. **`clusterctl init --infrastructure metal3` does not install a working Metal3.** CAPM3 installs and immediately crash-loops because the `BareMetalHost` CRD doesn't exist yet. BMO must be applied first. Every symptom surfaces as a healthy-looking namespace with a restarting pod.
2. **The generated `Metal3MachineTemplate` has no `hostSelector`.** Without one, CAPM3 binds machines to *any* available host — which works, quietly, on the wrong hardware.
3. **ClusterClass v1beta2 changed four shapes at once** (template refs take `apiVersion`, patch selectors use `matchResources`, clusters use `classRef.name`, and `Metal3MachineTemplate` uses `diskFormat` not `format`). All four fail at apply time, not at upgrade time.
4. **The supported CAPI/CAPM3 pairing is narrower than the version numbers suggest.** CAPI 1.15.0 pairs only with CAPM3 1.15.0-rc. CAPI 1.14.5 + CAPM3 1.14.3 is the GA pair; mixing across minors reconciles happily and leaves you without an upgrade path.

## Versions this was written against

| Component | Version | Note |
|---|---|---|
| Cluster API | v1.14.5 | Pinned to the CAPM3-paired line |
| cluster-api-provider-metal3 (CAPM3) | v1.14.3 | Built against CAPI 1.14.4; 1.14.5 is in-window |
| baremetal-operator (BMO) | v0.14.3 | Ships the `BareMetalHost` CRD |
| Ironic Standalone Operator (IrSO) | v0.12.0 | Supported way to deploy Ironic |
| Kubernetes (workload) | v1.34.x | CAPM3 1.14 tested through 1.37 |

CAPI v1.15.0 exists but pairs with **CAPM3 v1.15.0-rc.0**, which is not GA. Running CAPI 1.15.0 alongside CAPM3 1.14.3 will reconcile — and is outside the supported matrix, with no documented upgrade path. Pin the pair.

Check `docs/06-upgrades.md` before pinning anything newer: CAPI's provider/contract versioning is the thing that breaks silently.

## Quick start

```bash
git clone https://github.com/BrandenCobb/capi-metal3-lab.git
cd capi-metal3-lab

cp env/variables.example.env env/variables.env
$EDITOR env/variables.env

make check      # verify toolchain + provider availability (read-only)
make mgmt       # kind management cluster
make providers  # cert-manager, BMO, CAPI core, kubeadm, CAPM3
make hosts      # render BareMetalHost manifests (prompts before apply)
make cluster    # render workload cluster manifests (never applies)
make verify     # lab health report (read-only)
make validate   # yamllint + shellcheck + kubeconform
make teardown   # delete everything (prompts twice)
```

Every target that mutates a system is separate from every target that renders manifests. `make help` lists them all.

**Requirements:** `docker`, `kind`, `kubectl`, `clusterctl`, `yq`, `jq`. Optional for validation: `kubeconform`, `yamllint`, `shellcheck`, `envsubst`.

## Conventions

- **Numbered scripts, verb-first names.** `20-install-providers.sh` installs; `40-generate-cluster.sh` renders and never applies. Nothing hides behind a wrapper you can't read.
- **Rendered artefacts never live in git.** `rendered/` and `env/variables.env` are ignored because they contain credentials and kubeconfigs.
- **BMC passwords are placeholders in every committed file.** The CI job fails the build if a real-looking credential appears.
- **Versions are pinned in one place** (`env/variables.example.env`) and referenced by every script.
- **Claims about Metal3 behaviour carry a version** — the project moves fast enough that an unqualified statement is wrong within a release.

## Contributing

Issues and corrections are welcome — especially "I ran this on hardware X and here's what broke," which is the one thing this repo can't generate for itself. See `CONTRIBUTING.md` for scope and what to include in a report. Security-relevant issues: see `SECURITY.md`.

## License

Apache-2.0. See [LICENSE](LICENSE).

---

Built and maintained by [Branden Cobb](https://github.com/BrandenCobb) — platform and infrastructure engineering, Kubernetes lifecycle, and the occasional bare-metal lab.
