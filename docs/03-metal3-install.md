# 03 — Install Ironic, BMO, CAPI, and CAPM3

## The order, and why it isn't what you'd guess

Upstream Metal³ installs in this order:

```
1. Ironic            ← does the actual provisioning
2. Bare Metal Operator (BMO)   ← owns BareMetalHost, drives BMCs
3. CAPI core + kubeadm bootstrap/control-plane
4. CAPM3             ← clusterctl init --infrastructure metal3
```

**`clusterctl init --infrastructure metal3` installs CAPM3 only.** It does not install BMO, and it does not install Ironic. Verified the hard way: after a "successful" init on a clean kind cluster, `capm3-controller-manager` came up and immediately began crash-looping on:

```
E kind.go:77] "if kind is a CRD, it should be installed before calling Start"
  err="no matches for kind \"BareMetalHost\" in version \"metal3.io/v1alpha1\""
```

The `BareMetalHost` CRD was simply absent. If you install only via `clusterctl`, you get a management cluster that looks healthy in `kubectl get pods` and can never provision anything.

Confirm what you actually got:

```bash
kubectl api-resources | grep baremetalhost      # empty means BMO is missing
```

## Step 1 — Ironic

Metal³ runs Ironic as containers, in-cluster or out-of-cluster. You need at minimum:

- `ironic` (API + conductor)
- `ironic-ipa-downloader` (fetches and caches the IPA ramdisk)
- a database (MariaDB or SQLite depending on the deployment)
- an HTTP server for the boot images

Upstream reference: <https://book.metal3.io/ironic/introduction.html> and the ironic installation guide.

**The supported in-cluster path is the Ironic Standalone Operator (IrSO), not hand-rolled manifests.** IrSO takes an `Ironic` custom resource and renders the Deployment, Service, image cache, and — optionally — dnsmasq/keepalived and MariaDB wiring:

```bash
export IRS_VERSION="v0.13.0"
kubectl apply -f "https://github.com/metal3-io/ironic-standalone-operator/releases/download/${IRS_VERSION}/install.yaml"

cat <<'EOF' | kubectl apply -f -
apiVersion: ironic.metal3.io/v1alpha1
kind: Ironic
metadata:
  name: ironic
  namespace: baremetal-operator-system
spec:
  replicas: 1
  version: "39.0"   # keep the Ironic major in step with the IPA image (env: IRONIC_IMAGE / IPA_IMAGE_URL)
  database:
    # replace with credentialsName: <secret> + a MariaDB deployment for anything
    # other than a throwaway lab — SQLite is ephemeral (see below)
    credentialsName: ""
EOF
```

Three IrSO facts that matter operationally:

| Fact | Consequence |
|---|---|
| Default Ironic DB is **SQLite and ephemeral** | An Ironic pod restart loses every node record. BMO re-adopts provisioned hosts, but in-flight inspection/cleaning/provisioning restarts from scratch. Use MariaDB for anything persistent. |
| Ironic runs **hostNetwork** | IrSO schedules one pod, node-pinned to a control plane by default. It can't be live-migrated, and a restart interrupts provisioning. Plan a maintenance window, not a rolling update. |
| IrSO **does not issue certificates** | The Ironic TLS cert needs SANs for `<ironic>.<ns>.svc` *and* the provisioning IP, or BMO can't connect. |

For a lab, the fastest path to a fully working stack is `metal3-io/metal3-dev-env`, which brings up Ironic + BMO + sushy-tools + libvirt VMs as emulated bare metal in one shot. This repo's own Path A (`scripts/15-emulated-hosts.sh`, see `docs/10-emulated-lab.md`) is the smaller, readable version of the same idea.

**This repo does not vendor an in-cluster Ironic or IrSO deployment**, deliberately: Ironic's topology (in-cluster vs out, DB choice, TLS, which network it sits on, HA vs not) is the most environment-specific part of the stack, and a copy-pasted one is worse than none. Use IrSO as above, `scripts/15-emulated-hosts.sh` or `metal3-dev-env` for Path A, and the upstream guide for Path B.


## Step 2 — BMO

```bash
./scripts/20-install-providers.sh
```

applies the BMO release manifest before CAPM3:

```bash
kubectl apply -f https://github.com/metal3-io/baremetal-operator/releases/download/v0.14.4/baremetal-operator.yaml
```

That single file contains the `BareMetalHost` and related CRDs (13 CRDs including `baremetalhosts`, `dataimages`, `hostfirmwarecomponents`, `preprovisioningimages`), the operator Deployment, RBAC, a webhook, and a cert-manager `Certificate` + `Issuer` — so cert-manager must exist first.

Verify:

```bash
kubectl -n baremetal-operator-system get pods          # 1/1 Running
kubectl api-resources | grep baremetalhosts            # baremetalhosts  metal3.io/v1alpha1  true
```

## Step 3 — CAPI core + kubeadm providers

```bash
clusterctl init --core cluster-api --bootstrap kubeadm --control-plane kubeadm
```

### If you install the release manifests instead of using clusterctl

`kubectl apply -f cluster-api-components.yaml` is *not* equivalent, and the difference is silent until something is rejected:

- **Placeholders.** The manifests carry clusterctl-style variables such as `${CAPI_INSECURE_DIAGNOSTICS:=false}`. Applied raw, the controller exits with `invalid argument "${CAPI_INSECURE_DIAGNOSTICS:=false}" for "--insecure-diagnostics"`. Resolve `:-`/`:=` defaults before applying (`scripts/55-crd-contract.sh` does this), or use clusterctl.
- **Feature gates default off.** The shipped args are `--feature-gates=MachinePool=true` on core and `ClusterTopology=false,MachineTaintPropagation=false` on the kubeadm control-plane provider. Result: `ClusterClass` and topology `Cluster` objects are rejected with *"can be set only if the ClusterTopology feature flag is enabled"*, and `MachineDeployment` taints are rejected with *"taints are not allowed to be set when the feature gate MachineTaintPropagation is disabled"*. Patch the deployment args and restart the controller.
- **Replacing, not appending.** A second `--feature-gates` flag is a coin flip on which value wins. Rewrite the existing flag's value.

`scripts/55-crd-contract.sh` does all three, and CI runs it, so these stay true rather than becoming folklore.

## Step 4 — CAPM3

```bash
clusterctl init --infrastructure metal3:v1.14.4 --ipam ipam:v1.14.4
```

Once BMO and its CRDs exist, CAPM3's `baremetalhost` informer starts cleanly:

```
I controller.go:302] "Starting Controller" controller="baremetalhost" controllerKind="BareMetalHost"
```

That log line is the real "Metal3 is installed" signal. If you don't see it, the CRD wasn't there when CAPM3 started — restart CAPM3 after installing BMO.

## What gets installed where

| Component | Namespace | Role |
|---|---|---|
| Ironic + IPA downloader | your choice (`metal3-dev-env` uses `baremetal-operator-system`) | Inspect, clean, write images |
| `baremetal-operator-controller-manager` | `baremetal-operator-system` | Owns `BareMetalHost`, drives BMCs |
| `capm3-controller-manager` | `capm3-system` | `Metal3Cluster`, `Metal3Machine`, `Metal3MachineTemplate` |
| CAPI core / kubeadm | `capi-system`, `capi-kubeadm-*` | Cluster and machine lifecycle |

## Configure BMO → Ironic

BMO reaches Ironic via a Secret in its namespace. Check what it's pointing at:

```bash
kubectl -n baremetal-operator-system get secret ironic -o yaml 2>/dev/null | head
kubectl -n baremetal-operator-system get deploy baremetal-operator-controller-manager \
  -o jsonpath='{range .spec.template.spec.containers[0].env[*]}{.name}={.value}{"\n"}{end}' \
  | grep -i ironic
```

| Setting | Meaning |
|---|---|
| `IRONIC_ENDPOINT` | e.g. `https://ironic-service.baremetal-operator-system.svc:6385` |
| `DEPLOY_KERNEL_URL` / `DEPLOY_RAMDISK_URL` | the deploy image the host boots into |
| `IRONIC_CACERT_FILE` | CA BMO uses to trust Ironic's TLS |
| `PROVISIONING_IP` / `PROVISIONING_INTERFACE` | only for PXE boot |

## Expose Ironic to the hosts

Hosts are outside the cluster network, so Ironic must be reachable from them:

1. **LoadBalancer / MetalLB** with an IP on the bare-metal network (preferred)
2. **HostNetwork on a dedicated node** with a static route to the provisioning segment
3. **kind port mapping** — lab only

Test from a machine on the *host* network, not from your laptop:

```bash
curl -k https://<IRONIC_IP>:6385/v1/     # expect a JSON version document
```

## Common failure at this step

**Certificate x509 errors on `kubectl apply`.** cert-manager installed after CAPM3/BMO. Re-run the install script in the documented order; don't hand-patch the secrets.

**`clusterctl init` "hangs" for 10+ minutes.** It's usually pulling Ironic and provider images over a slow link, or waiting on cert-manager's webhook, which needs its CA secret rotated. Re-running is idempotent and safe.

**`unrecognized format "int64"` / `"int32"` spam during `clusterctl init`.** Cosmetic. `clusterctl` is walking OpenAPI schemas in the provider bundle and doesn't recognise those format strings; it still installs every object. Observed on the Metal3 provider install for CAPM3 v1.14.3. Confirm success by checking the namespace, not the log noise:

```bash
kubectl -n capm3-system get pods            # 1/1 Running
kubectl api-resources | grep baremetalhost  # CRD present
```


**CAPM3 crash-looping on `no matches for kind "BareMetalHost"`.** BMO isn't installed (step 2). This is the single most common Metal3 setup failure and it produces no useful error message in `kubectl get pods`.

Next: `04-register-hosts.md`.
