# Changelog

All notable changes to this lab. Versions are lab snapshots, not a release schedule.

Format loosely follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added
- **Host inventory schema** — `scripts/30-register-hosts.sh` now reads `STATE|RACK|GPU_MODEL|GPU_COUNT` after `ROOT_WWN` (12-field line; the 8-field form still works), validates `state` (`ready|quarantined|maintenance`), MAC address, and GPU count, and emits `state`, `rack`, `gpu-model`, `gpu-count` as `BareMetalHost` labels — the exact labels `cluster/gpu/`'s `hostSelector` requires. `cluster/hosts.env.example` includes GPU hosts and a quarantined one; CI renders the example and asserts the labels
- **Hardened validation gate** — `cluster/gpu/validation-gate.yaml` now *asserts* ECC enabled, zero pending retired pages and zero uncorrected volatile ECC errors (previously printed only), checks topology, parameterises `EXPECTED_GPUS`, and preflights the container toolset (nvidia-smi, dcgmi, all_reduce_perf, ibdev2netdev, kubectl) instead of failing mid-run
- **CI keeps itself active** — `validate.yaml` runs weekly (`schedule`) and on `workflow_dispatch`, with read-only token permissions and concurrency cancellation; `.github/dependabot.yml` keeps GitHub Actions current while explicitly leaving provider pins to `scripts/05-resolve-versions.sh`
- **README: "Built for GPU fleets"** — the GPU node lifecycle (hostSelector → taint → validation gate → schedulable / quarantine) as a diagram with links to the manifests and docs

### Changed
- **Provider set bumped** — CAPM3 `v1.14.3` → `v1.14.4`, BMO `v0.14.3` → `v0.14.4`, IPAM `v1.14.3` → `v1.14.4`, IrSO `v0.12.1` → `v0.13.0`, cert-manager `v1.21.3` → `v1.22.0` (CAPI stays `v1.14.5`; `v1.15.1` held back for lack of a GA Metal3 1.15). Caught by the `versions` CI gate, resolved with `scripts/05-resolve-versions.sh --update`, docs/defaults synced, contract re-verified
- **Contract gate retry** — `scripts/55-crd-contract.sh` now retries a manifest briefly when admission returns `failed to call webhook` / `connection refused` mid-rollout, instead of failing intermittently right after provider install

### Planned
- Ironic via Ironic Standalone Operator, walked through end to end (docs only today)
- Real-BMC provisioning report with hardware/firmware notes
- In-place OS upgrade path (currently replacement-only)

## [0.2.0] — 2026-12-16

### Added
- **Path A emulated lab** — `scripts/15-emulated-hosts.sh` (`up|sushy|ironic|bmh|provision|deprovision|cycle|status|down`), `cluster/emulated/`, `docs/10-emulated-lab.md`. Full lifecycle proven: three libvirt/QEMU UEFI VMs behind `sushy-tools` reach `available` with real IPA inventory, deploy in ~36 s, boot the written image to a login prompt, and cycle `provisioned → deprovisioning → available → provisioned` with no manual reset. `make emu-up|emu-sushy|emu-ironic|emu-bmh|emu-provision|emu-deprovision|emu-cycle|emu-status|emu-down`
- `cluster/gpu/` — a GPU node pool expressed as objects: `Metal3MachineTemplate` with `hostSelector` on `gpu-model` + `state: ready`, `MachineDeployment` with the validation taint (`propagation: OnInitialization`), the validation gate Job, and GPU Operator values for a driver-in-image fleet. All CAPI/Metal3 objects pass `kubectl apply --dry-run=server` against live v1beta2 CRDs
- `scripts/55-crd-contract.sh` — installs the locked release manifests in the documented order in a throwaway kind cluster, verifies each against its pinned sha256, then server-dry-runs every manifest in `cluster/`. Catches provider API drift that yamllint/kubeconform cannot see; CI job `contract` runs it. Verified end to end: `checked 5 manifests, failures: 0`
- `docs/11-gpu-datacenter-lifecycle.md` — the loop around Metal3 as a single table of "what Metal3 does / what you own", the five rules that cost money when broken, and where Metal3 stops
- `docs/12-version-policy.md` + `scripts/05-resolve-versions.sh` — resolves the newest *proven* provider set at install time (GA only, CAPI↔CAPM3↔BMO↔IPAM minors paired), pins release-manifest sha256, records `held_back`, and fails CI on drift or a lock older than 30 days. Committed lock: `env/versions.lock.json`
- `make versions` / `versions-update` / `versions-check` / `verify-all`; CI job `versions`
- README claims table: every assertion has a command and a CI job

## [0.1.0] — 2026-12-11

First working snapshot. Everything below was executed on a kind management cluster during authoring, except where marked.

### Added
- Architecture and `BareMetalHost` state-machine walkthrough (`docs/00`)
- Prerequisite checklist covering BMC capabilities, RAID/root-device hints, PXE vs virtual media, DNS, NTP, TLS, images, capacity (`docs/01`)
- Management-cluster bootstrap on kind with port mappings for host reachability (`docs/02`, `scripts/10`)
- Install sequence: cert-manager → BMO → CAPI core/kubeadm → CAPM3 (`docs/03`, `scripts/20`)
- Host registration from a one-line-per-host inventory to applied `BareMetalHost` objects (`docs/04`, `scripts/30`)
- Workload-cluster generation and provisioning walkthrough, including the not-obvious template variables (`docs/05`, `scripts/40`)
- Compatibility matrix, provider upgrades, Kubernetes skew rules, drain behaviour, rollback (`docs/06`)
- Ten failure signatures with root cause and fix, ordered by frequency (`docs/07`)
- Production-readiness gates across management plane, host lifecycle, provisioning path, delivery, certificates, observability (`docs/08`)
- ClusterClass + managed topology, with the v1beta2 API-shape corrections (`docs/09`, `cluster/fleet/`)
- CI: yamllint, shellcheck, kubeconform, ClusterClass render check, committed-credential scan

### Verified during authoring
- cert-manager, BMO (with `BareMetalHost` CRD), CAPI core, kubeadm and CAPM3 all reach `Running`
- `cluster/fleet/clusterclass.yaml` applies to a live cluster; `example-cluster.yaml` passes server-side dry run against it
- `clusterctl generate cluster` renders the Metal3 template at the pinned versions

### Found and documented
- `clusterctl init --infrastructure metal3` installs CAPM3 only — no `BareMetalHost` CRD, and CAPM3 crash-loops until BMO is applied separately
- The generated `Metal3MachineTemplate` has no `hostSelector`, so machines bind to any available host
- ClusterClass v1beta2 changes four shapes at once (`templateRef.apiVersion`, `matchResources`, `classRef.name`, `diskFormat`)
- CAPI 1.15.0 pairs only with CAPM3 1.15.0-rc; the GA pair is CAPI 1.14.5 + CAPM3 1.14.3
- `unrecognized format "int64"` noise during `clusterctl init` is cosmetic

### Known gaps
- No end-to-end provisioning against a real BMC
- No Ironic deployment vendored (deliberate — see `docs/03`)
- Upgrade runbook written from upstream documentation, not executed
