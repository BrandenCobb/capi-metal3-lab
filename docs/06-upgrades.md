# 06 — Upgrades, scaling, and rollback

Three separate things get called "an upgrade", and conflating them is how clusters break:

| What | Command | Risk |
|---|---|---|
| **Provider upgrade** (CAPI/CAPM3/BMO versions) | `clusterctl upgrade apply` | Medium — contract changes, CRD migrations |
| **Control-plane Kubernetes version** | edit `KubeadmControlPlane.spec.version` | High — rolling rebuild of the API servers |
| **Node OS / machine image** | edit `Metal3MachineTemplate.spec.template.spec.image` | High — rolls machines in place, workload disruption |

## The compatibility matrix (pin the whole pair, not just core)

CAPI providers are built against a specific CAPI minor. Mixing across minors *reconciles* — which is the trap — while putting you outside the supported matrix with no documented upgrade path.

| CAPI | CAPM3 | BMO | Ironic | Status |
|---|---|---|---|---|
| v1.14.5 | v1.14.3 | v0.14.3 | 39.x (Path A validated 39.0.1; IrSO 0.12) | **Recommended.** What this repo pins |
| v1.13.x | v1.13.7 | v0.13.x | 35.x | Previous minor, still supported |
| v1.15.0 | v1.15.0-rc.0 | v0.15.x-rc | 39.x | Release candidate — test only |
| v1.14.x | v1.15.0-rc.0 | — | — | **Unsupported mix.** Reconciles anyway. Don't |

Rules that follow from it:

- **Two-minor support window** for CAPM3, **three branches** for Ironic (`ironic-image` 39.0 / 38.0 / 37.0 supported).
- **CAPI supports management clusters at n-4 and workload clusters at n-5**; upgrade control planes one minor at a time, workers within n-3.
- **`v1beta1` is on a removal path** — CAPI 1.16 is slated to stop serving it, with contract compatibility targeted for removal around April 2027. Any hand-written manifest or ClusterClass patch still emitting `v1beta1` fails hard at that point, not before.
- **CAPM3 1.14 removed the legacy `providerID` format.** If your `KubeadmConfigTemplate` sets `--provider-id=metal3://{{ ds.meta_data.uuid }}`, new nodes stop matching Machines on the *next rollout*, not at upgrade time. Remove it first.

## Provider upgrades

### Check what you have and what's compatible

```bash
clusterctl version
clusterctl upgrade plan
```

`upgrade plan` is the whole point of this step — it prints the *next* available version for each provider and tells you whether the contract is compatible. Do not jump providers by hand-editing image tags.

### Apply

```bash
clusterctl upgrade apply --contract v1beta2
```

Then the same for the infra provider:

```bash
clusterctl upgrade apply --infrastructure metal3:v1.14.3
```

### The contract version trap

CAPI's provider contract (`v1alpha3` → `v1alpha4` → `v1beta1` → `v1beta2`) is a hard compatibility boundary. A provider built against an older contract will reconcile against a newer core provider and *appear to work* while silently skipping fields — usually the ones you added last month.

Rules:
1. Read the CAPI release notes for the contract you're moving to; check the provider's `metadata.yaml` for the contract it supports.
2. Upgrade **core first**, then infra, then bootstrap/control-plane. Reverse order and the newer provider talks to an older API server.
3. Never straddle a contract across a fleet. Upgrade the management cluster's providers fully, *then* touch workload clusters.

### CRD migration gotcha

Some majors ship CRD schema changes that require a storage version migration. `clusterctl upgrade apply` handles the apply, but an in-flight field removal (e.g. a deprecated field with a conversion webhook) will make old objects unreadable until migrated. Check:

```bash
kubectl get crd machines.cluster.x-k8s.io -o jsonpath='{.status.storedVersions}'
```

More than one entry after an upgrade means a migration is pending. Run the migration job the release notes specify before you consider the upgrade done.

## Control-plane Kubernetes version

### The skew rules (memorise these)

- **kubelet may be up to 3 minor versions older than kube-apiserver.**
- **kube-apiserver must not be newer than the oldest kube-apiserver by more than 1 minor version** during a rolling upgrade.
- **You cannot skip a minor version.** v1.33 → v1.34 → v1.35, never v1.33 → v1.35.

Practical effect: CAPI's rolling strategy upgrades one control-plane machine at a time, which satisfies the second rule automatically. Your job is to never set `spec.version` more than one minor ahead of what's running.

### Do it

```bash
# 1. Get a compatible node image FIRST. The K8s version must exist in the image.
#    Bumping spec.version without a matching image leaves machines unable to join.

# 2. Pre-pull nudge (optional, cuts rollout time substantially)
kubectl -n metal3 annotate kubeadmcontrolplane lab-01-control-plane \
  cluster.x-k8s.io/cluster-api-autoscaler-node-group-max-size=0 2>/dev/null || true

# 3. Bump
kubectl -n metal3 patch kubeadmcontrolplane lab-01-control-plane \
  --type merge -p '{"spec":{"version":"v1.34.2"}}'

# 4. Watch the rollout — one CP machine at a time
kubectl -n metal3 get machines -w
kubectl -n metal3 get kubeadmcontrolplane lab-01-control-plane \
  -o jsonpath='{.status.updatedReplicas}/{.status.replicas}{"\n"}'
```

Expect a control-plane machine to be **deleted and re-created**, not patched in place. On bare metal that means a full image write per control-plane node — 10–20 minutes each. A three-node CP upgrade is an hour of real time. Plan windows accordingly; people quote their cloud CAPI numbers and are off by 5x.

### Drain behaviour

Metal3 deletes the `Machine` and lets CAPM3 handle the node: it cordons and drains **before** the BMH is deprovisioned. In CAPI v1beta2 the timeout field moved under `deletion`:

```yaml
spec:
  deletion:
    nodeDrainTimeoutSeconds: 300      # v1beta2 (was nodeDrainTimeout in v1beta1)
    nodeVolumeDetachTimeoutSeconds: 0
```

If a drain hangs (PDBs, a DaemonSet with empty `spec.updateStrategy`, a bare pod), the upgrade stalls with the machine in `Deleting` and the node still `Ready,SchedulingDisabled`. Fix the drain blocker; do not delete the BMH to force progress — that's how you get a node whose workload is gone but whose etcd member still thinks it's a leader.

```bash
kubectl --kubeconfig rendered/lab-01.kubeconfig get pdb -A
kubectl --kubeconfig rendered/lab-01.kubeconfig get pods -A --field-selector=status.phase!=Running
kubectl -n metal3 get machine <name> -o yaml | grep -A10 conditions
```

## Node OS / image upgrades

The image lives in the `Metal3MachineTemplate`, which is **immutable** in place. The pattern is: create a new template, point the KCP/MachineDeployment at it, let the rollout happen.

```bash
# 1. copy the existing template to a new name with the new image
kubectl -n metal3 get metal3machinetemplate lab-01-control-plane -o yaml \
  | yq 'del(.metadata.creationTimestamp,.metadata.uid,.metadata.resourceVersion,.status)' \
  | yq '.metadata.name = "lab-01-control-plane-v2"' \
  | yq '.spec.template.spec.image.url = "http://.../ubuntu-24.04-v2.qcow2"' \
  | yq '.spec.template.spec.image.checksum = "sha256:..."' \
  > rendered/cp-template-v2.yaml
kubectl apply -f rendered/cp-template-v2.yaml

# 2. repoint the control plane
kubectl -n metal3 patch kubeadmcontrolplane lab-01-control-plane --type merge \
  -p '{"spec":{"machineTemplate":{"infrastructureRef":{"name":"lab-01-control-plane-v2"}}}}'
```

Keep the old template until the rollout is verified. It's your rollback target.

## Rollback

| Situation | Rollback |
|---|---|
| Provider upgrade broke reconciliation | `clusterctl upgrade apply --core cluster-api:v<previous>` — downgrades are supported within a contract |
| K8s version bump is failing (nodes won't join) | Patch `spec.version` back **only if the API server hasn't been upgraded yet**; once etcd has been written by a newer version, downgrade is not supported. Restore etcd instead. |
| Image rollout is bad | Repoint the template ref at the previous template name |

**The honest version:** Kubernetes minor upgrades are not rollback-able once etcd has been migrated. The real rollback plan is "restore etcd from the snapshot you took before the upgrade". Test that restore, on this lab, before you do it in production. `docs/08-production-readiness.md` treats etcd backup as a hard gate for exactly this reason.

## Scaling

```bash
# workers
kubectl -n metal3 scale machinedeployment lab-01-md-0 --replicas=5

# control plane (odd numbers only; etcd quorum)
kubectl -n metal3 patch kubeadmcontrolplane lab-01-control-plane --type merge \
  -p '{"spec":{"replicas":5}}'
```

Scale-up consumes `available` hosts via the machine template's `hostSelector`. If no host matches, the `Machine` sits in `Provisioning` with no host assigned and **no error** — check `kubectl -n metal3 get metal3machines` for one with an empty `spec.providerID` and look for the scheduling event on the `MachineDeployment`.

Next: `07-troubleshooting.md`.
