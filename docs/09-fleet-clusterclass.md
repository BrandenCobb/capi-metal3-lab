# 09 — A fleet, not a pile of clusters

Five clusters managed as five hand-maintained YAML files is five platforms wearing the same name. The moment one of them drifts, you're running a fleet of snowflakes.

`ClusterClass` fixes the *shape* of a cluster once, and every cluster becomes a small instance of it. This is the part of CAPI that matters at fleet scale, and it's the part most labs skip.

## The model

```
ClusterClass (versioned, in git)
   ├── controlPlane: KubeadmControlPlaneTemplate
   │      └── infrastructure: Metal3MachineTemplate
   ├── workers.machineDeployments[].template: KubeadmConfigTemplate
   │      └── infrastructure: Metal3MachineTemplate
   └── variables[]: image, host class, network data
                    │
                    ▼
Cluster (topology: managed)   ← 15 lines, per cluster
   spec.topology.class: metal3-lab-v1
   spec.topology.version: v1.34.2
   spec.topology.variables: { imageURL: ..., imageChecksum: ... }
```

## Why this changes upgrades

With standalone clusters, a Kubernetes bump is a per-cluster sed on `spec.version` and a manual watch. With a managed topology, the class carries the version and you bump the class — every cluster referencing it rolls forward under its own controller, one machine at a time, within its own capacity.

That's the difference between "a fleet upgrade is a week of evenings" and "a fleet upgrade is a reviewed commit".

## The skeleton

`cluster/fleet/clusterclass.yaml` in this repo is a minimal but real ClusterClass for Metal3, validated by server-side dry run against CAPM3 v1.14.4 + CAPI v1.14.5.

### API shape gotchas (v1beta2, all verified by dry run)

| Gotcha | Wrong | Right |
|---|---|---|
| Template refs use `apiVersion` including the version | `apiGroup: infrastructure.cluster.x-k8s.io` | `apiVersion: infrastructure.cluster.x-k8s.io/v1beta2` |
| Patch selector no longer takes `match` | `selector.match: ControlPlane` | `selector.matchResources.controlPlane: true` |
| Patch selector for a worker class | `match: MachineDeployment` | `matchResources.machineDeploymentClass.names: [default-worker]` |
| Cluster references the class by ref | `spec.topology.class: <name>` | `spec.topology.classRef.name: <name>` |
| `Metal3MachineTemplate` v1beta2 has no `image.format` | `image.format: qcow2` | omit it (format is inferred/stored server-side) |
| Empty `certSANs` is rejected | `certSANs: []` | omit the field, or list real SANs |
| Variables must declare `required` | `- name: x` + schema | `- name: x` + `required: true` + schema |

The important parts:


```yaml
apiVersion: cluster.x-k8s.io/v1beta2
kind: ClusterClass
metadata:
  name: metal3-lab-v1
spec:
  variables:
    - name: imageURL
      schema: { openAPIV3Schema: { type: string } }
    - name: imageChecksum
      schema: { openAPIV3Schema: { type: string } }
    - name: hostClass          # control-plane | worker — drives hostSelector
      schema: { openAPIV3Schema: { type: string } }
  patches:
    - name: image
      definitions:
        - selector:
            apiVersion: infrastructure.cluster.x-k8s.io/v1beta1
            kind: Metal3MachineTemplate
            match: ControlPlane
          jsonPatches:
            - op: add
              path: /spec/template/spec/image/url
              valueFrom:
                variable: imageURL
            - op: add
              path: /spec/template/spec/image/checksum
              valueFrom:
                variable: imageChecksum
```

And a cluster becomes:

```yaml
apiVersion: cluster.x-k8s.io/v1beta2
kind: Cluster
metadata:
  name: rack12-prod
  namespace: metal3
spec:
  topology:
    classRef:
      name: metal3-lab-v1        # v1beta2: classRef.name, NOT `class:`
    version: v1.34.2
    controlPlane:
      replicas: 3
    workers:
      machineDeployments:
        - class: default-worker
          name: md-0
          replicas: 6
    variables:
      - name: imageURL
        value: http://image-server/images/ubuntu-24.04-v1.34.2.qcow2
      - name: imageChecksum
        value: sha256:...
```

Full working example: `cluster/fleet/example-cluster.yaml`.

## Fleet upgrade, in order

```
1. Build and publish the new node image. Verify checksum.
2. Bump the ClusterClass variable defaults (or per-cluster overrides) in a PR.
3. Pick ONE canary cluster. Merge a version bump for it only.
4. Watch: control plane first, then workers, one at a time.
5. Verify: node versions, pod disruption, CNI health, workload SLOs.
6. Roll the next wave. Waves = racks or regions, never "everything".
7. Keep the previous ClusterClass version in git — it's your rollback target.
```

Gate every wave on the previous wave's health signals, not on a clock. Wave-based rollout with an assertion between waves is the whole discipline.

## Rules that keep a fleet manageable

| Rule | Why |
|---|---|
| Exactly one ClusterClass per hardware/OS family | Two classes for one family is drift with extra steps |
| ClusterClass in git, applied by GitOps | The API object is derived, never hand-edited |
| Per-cluster overrides only for variables, never structure | Structure changes belong in a new class version |
| Never two class versions live in the same wave | You lose the ability to attribute a regression |
| Host labels carry the hardware class | The class selects on labels; unlabelled hosts become unschedulable |
| Fleet capacity margin ≥ one wave | A wave that can't get hosts stalls half-upgraded — the worst state |

## Capacity math for a wave

For a wave of *N* clusters, each with *C* control-plane and *W* worker machines, a rolling upgrade needs, at peak, the old machine **and** the new machine to exist simultaneously for the machine being replaced:

```
extra hosts needed ≈ N × 1        # one in-flight machine per cluster
extra IPs needed   ≈ N × 2        # old + new during the swap
```

That's the number to check against `available` hosts and DHCP pool headroom before you merge the PR. It is also the exact reason address exhaustion shows up during upgrades and never during steady state.

## When to use ClusterClass at all

Use it when you have ≥3 clusters that should be alike. Below that, standalone cluster manifests are simpler and the abstraction costs more than it saves. Above ~10, not using it is not an option.
