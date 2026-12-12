# 05 — Provision the first workload cluster

## Generate the manifests

```bash
./scripts/40-generate-cluster.sh
```

Which sets the variables `clusterctl` needs and renders the Metal3 template:

```bash
export CLUSTER_NAME=lab-01
export NAMESPACE=metal3
export KUBERNETES_VERSION=v1.34.1
export CONTROL_PLANE_MACHINE_COUNT=3
export WORKER_MACHINE_COUNT=2
export CLUSTER_APIENDPOINT_HOST="api.lab-01.example.com"
export CLUSTER_APIENDPOINT_PORT=6443

# image the hosts will be written with
export IMAGE_URL="http://<image-server>/images/ubuntu-24.04-kubeadm-v1.34.qcow2"
export IMAGE_CHECKSUM="sha256:<...>"
export IMAGE_CHECKSUM_TYPE=sha256
export IMAGE_FORMAT=qcow2

# kubeadm extras: pod CIDR, kubelet args, labels
export CTLPLANE_KUBEADM_EXTRA_CONFIG="..."
export WORKERS_KUBEADM_EXTRA_CONFIG="..."

clusterctl generate cluster ${CLUSTER_NAME} \
  --infrastructure metal3:v1.14.3 \
  --kubernetes-version ${KUBERNETES_VERSION} \
  --control-plane-machine-count ${CONTROL_PLANE_MACHINE_COUNT} \
  --worker-machine-count ${WORKER_MACHINE_COUNT} \
  > rendered/${CLUSTER_NAME}.yaml
```

If `clusterctl` complains about missing variables, that list **is** your to-do list — it names every unset variable it needs, which is why this beats hand-writing manifests.

### Two things the template will bite you on

**1. `*_KUBEADM_EXTRA_CONFIG` must be empty or a valid indented YAML fragment.** Setting it to `{}` produces a document that fails to parse:

```
Error: failed to parse yaml: ... error converting YAML to JSON:
yaml: line 36: did not find expected key
```

The variable is substituted verbatim into the `kubeadmConfigSpec`, so leave it empty (`''`) unless you're supplying correctly-indented YAML.

**2. The generated `Metal3MachineTemplate` has no `hostSelector`.** Confirmed against CAPM3 v1.14.3 — the default template ships without one, which means CAPM3 will bind to *any* available host. Add it explicitly before applying:

```yaml
spec:
  nodeReuse: false
  template:
    spec:
      hostSelector:
        matchLabels:
          role: control-plane   # must match a label on your BareMetalHosts
```


## What you got

| Kind | Purpose |
|---|---|
| `Cluster` | Owns the endpoint and wiring to the infra cluster |
| `Metal3Cluster` | Tells CAPM3 which network config the cluster uses |
| `KubeadmControlPlane` | Control-plane machines + rolling upgrade strategy |
| `Metal3MachineTemplate` (CP + worker) | The hardware "shape": image, host selector, network data |
| `MachineDeployment` | Worker replicas |
| `Metal3DataTemplate` (optional) | Per-host network config (netplan) rendered from a template |

Read the rendered file before applying. Specifically check:

```bash
yq 'select(.kind=="Metal3MachineTemplate") | .spec.template.spec' rendered/lab-01.yaml
```

for `hostSelector.matchLabels` — that's what decides *which physical hosts* get consumed. It is **absent by default** (verified against CAPM3 v1.14.3), and without it CAPM3 binds to any `available` host it finds. A selector that matches too broadly will eat hosts you meant to keep spare.

## Apply

```bash
kubectl apply -f rendered/lab-01.yaml
```

Then watch, in this order — each layer only advances when the one below it does:

```bash
# 1. cluster and infra objects
kubectl -n metal3 get cluster,machine,kubeadmcontrolplane

# 2. the hosts being consumed
kubectl -n metal3 get bmh -o wide

# 3. state transitions on the host
kubectl -n metal3 get bmh -w
```

A healthy first provision looks like:

```
bmh:      available → provisioning → provisioned
machine: Pending → Provisioning → Provisioned → Running
cluster: Provisioning → Provisioned
```

Wall clock: 10–25 minutes for a 3+2 cluster, dominated by image writes. Virtual media on old BMCs adds 5–15 minutes per host.

## Get the kubeconfig

```bash
clusterctl get kubeconfig lab-01 > rendered/lab-01.kubeconfig
export KUBECONFIG=rendered/lab-01.kubeconfig
kubectl get nodes
```

Nodes will be `NotReady` until a CNI is installed. That is expected, not a Metal3 problem — the `Machine` objects go `Running` while the nodes sit `NotReady`, and people misread this as a provisioning failure every single time.

```bash
# pick one; Cilium here because it's what most labs and NVIDIA-adjacent shops run
helm repo add cilium https://helm.cilium.io && helm repo update
helm install cilium cilium/cilium --namespace kube-system \
  --set ipam.mode=kubernetes --set k8sServiceHost=<endpoint> --set k8sServicePort=6443
```

Then:

```bash
kubectl get nodes        # Ready
kubectl get pods -A | grep -v Running
```

## Console access when it goes wrong

`kubectl logs` tells you what the *controller* thinks. When the host is wedged, you need the host:

```bash
# Redfish serial console (varies by vendor)
#  Dell:   https://<bmc>/redfish/v1/Systems/System.Embedded.1/SerialInterface
#  HPE:    /redfish/v1/Managers/1/SerialInterface
# Or just: ssh into the BMC and use `console` / `sol`
```

Ironic also records the last console output per node:

```bash
kubectl -n baremetal-operator-system exec deploy/ironic-conductor -- \
  ironic node-console node-<uuid> 2>/dev/null | tail -50
```

That console log is the single highest-signal debugging artifact in Metal3. Ninety percent of "it won't provision" answers are in the last 30 lines of it.

## Teardown a single cluster (keep the management cluster)

```bash
kubectl delete cluster lab-01 -n metal3
```

This deprovisions the hosts back to `available`. It does **not** delete the BMH objects — by design. If a host gets stuck mid-deprovision, see `07-troubleshooting.md` before you start deleting things.

Next: `06-upgrades.md`.
