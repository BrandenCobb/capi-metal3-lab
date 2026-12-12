# 02 — Management cluster

The management cluster is a normal Kubernetes cluster that runs CAPI. It can be kind, k3s, kubeadm, or a managed cluster. For a lab, kind is fastest and disposable — which is the point, because you *will* break this cluster while learning.

**Do not practice on the cluster you intend to keep.** Build a throwaway one first.

## Create it

```bash
./scripts/10-create-kind-mgmt.sh
```

Which does:

```bash
kind create cluster --name capi-mgmt --config - <<'EOF'
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
    extraPortMappings:
      # expose Ironic + image server to the host network so BMCs/VMs can reach them
      - containerPort: 30080
        hostPort: 30080
  - role: worker
EOF
```

Two decisions worth understanding:

1. **Port mappings.** With kind, anything the *hosts* must reach (Ironic, the image server) has to be published to the host. In a real deployment this is a LoadBalancer or a hostNetwork Service. Without it, provisioning fails at "cannot reach ironic" even though everything looks healthy inside the cluster.
2. **A worker node.** Ironic and the image server are not trivial workloads; giving them their own node keeps the management control plane from starving during concurrent provisions.

## What you should see

```bash
kubectl get nodes
# NAME                     STATUS   ROLES           AGE
# capi-mgmt-control-plane  Ready    control-plane   30s
# capi-mgmt-worker         Ready    <none>          25s
```

## If you're using k3s instead

k3s works, with two caveats:

- Disable the packaged Traefik/servicelb assumptions if you plan to expose Ironic yourself.
- `kubeadm` bootstrap still works — k3s is only the *management* cluster here; workload clusters are kubeadm-based unless you swap the bootstrap provider.

## Context discipline

Name your contexts and switch deliberately. The classic accident is applying workload-cluster manifests to the management cluster (or worse, the reverse) because you were in the wrong context:

```bash
kubectl config get-contexts
kubectl config use-context kind-capi-mgmt
```

Every script in this repo sets the context explicitly at the top. Keep that habit.

## Before you continue

```bash
kubectl get pods -A | grep -v Running | grep -v Completed   # expect: nothing
```

Next: `03-metal3-install.md`.
