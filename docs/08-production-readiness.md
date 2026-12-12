# 08 — Production readiness

The lab is a toy until every item below is true. Each row is a gate, not a suggestion — write the check, run it, and keep it running.

## Management plane

| Gate | Why | Check |
|---|---|---|
| Management cluster is HA (3 CP) | It is the only thing that can rebuild everything else. Single-node mgmt = single point of total loss | `kubectl get nodes -l node-role.kubernetes.io/control-plane` |
| **etcd snapshot + tested restore** | The only real rollback for a Kubernetes minor upgrade | Snapshot nightly; restore into a scratch cluster quarterly |
| Provider versions pinned in git | `clusterctl upgrade apply` to `latest` is not a change control process | Providers tracked in a manifest, not in a shell history |
| Management cluster upgrades are a change | Upgrading providers rolls webhooks and can suspend reconciliation | Announce, snapshot, upgrade, verify a test provision |
| Alerts on reconcile errors | A silently stuck controller is worse than a crash-looping one | `controller_runtime_reconcile_errors_total` alert |
| RBAC: humans are not cluster-admin | The mgmt cluster can reprovision every host in the fleet | `kubectl auth can-i \* \* --as=<user>` |

## Host lifecycle

| Gate | Why |
|---|---|
| `automatedCleaningMode: metadata` everywhere | Prevents cross-tenant disk state and stale machine-ids |
| Decommission runbook (BMH → available → physically removable) | Deleting BMHs directly is how you orphan Ironic state |
| Disk wiping verified on decommission | "It was reinstalled" is not evidence the old data is gone |
| Firmware/BIOS baseline documented per hardware type | A drifted BIOS can silently change boot order or RAID |
| `rootDeviceHints` by WWN, not device name | Device enumeration order is not stable across controllers |
| Host inventory reconciled to CMDB weekly | Ghost hosts (in CMDB, not in Metal3) break capacity planning |

## Provisioning path

| Gate | Why |
|---|---|
| Image server local to each site | A WAN image pull turns a 20-min rebuild into a multi-hour outage |
| Checksums pinned and verified in CI | A truncated image fails at the last step of a 30-min provision |
| DHCP pool sized for `2 × concurrent provisions` | See `07-troubleshooting.md` §2 — the rolling-upgrade case doubles demand |
| Subnet sizing enforced in automation, not documentation | CIDRs can't be grown later; the code is the only durable gate |
| Provisioning DHCP cannot answer on the bare-metal segment | Otherwise nodes reinstall themselves on lease expiry |
| Virtual media insert tested per BMC model | Vendor implementations differ; "supports Redfish" ≠ "inserts media reliably" |

## Delivery

| Gate | Why |
|---|---|
| All cluster definitions in git, applied by GitOps | `kubectl apply` from a laptop is not a deployment record |
| Cluster templates versioned (`ClusterClass`), not copied | Eight hand-copied cluster YAMLs is eight different platforms |
| Validation before apply: `clusterctl generate` + dry-run + kubeconform | Catches template variables and schema drift cheaply |
| Rollout ordering defined (CP before workers, one cluster at a time) | Fleet-wide simultaneous change is how you lose the fleet |
| Pre-flight capacity check for each rollout | A rollout that can't get hosts half-way through is worse than no rollout |

## Certificates and secrets

| Gate | Why |
|---|---|
| No manual certificate handling in any path | A single copy-paste error in a PEM is a cluster-wide TLS outage |
| **Certificates validated at template render time** | A malformed cert must fail the render, not the cluster. Sanity-check with `openssl x509 -noout -checkend 0` in the pipeline |
| Renewal is automated end to end | The dangerous step is the human step |
| BMC credentials in a sealed store, rotated | One shared BMC account for the fleet is a fleet-wide compromise |
| Keycloak/OIDC for human access | Local kubeconfig spread is unmanageable at fleet scale |

## Observability

| Gate | Why |
|---|---|
| Per-cluster health signals defined and alerting | "Is the cluster healthy?" should not require a human reading pods |
| Provisioning duration tracked as a metric | Drift here predicts failure before it happens |
| Ironic/BMO/controller metrics scraped | These controllers fail quietly |
| Runbooks linked from alerts | An alert without a runbook is an interruption, not a signal |
| On-call rotation with a defined escalation path | Someone must own a 3am failed provision |

## The three things that actually cause incidents

Distilled from the failure classes in this lab:

1. **Address space exhaustion** — subnets, DHCP pools, both. Cannot be fixed after the fact; must be prevented in automation.
2. **Manual steps in a critical path** — certificates emailed, images hand-checksummed, boot order set by hand. Every manual step is an outage waiting for a copy-paste error.
3. **State disagreement between controllers** — BMH vs Ironic, Cluster vs Metal3Machine. Back up related state *together*, and never "reset" one side only.

## Pre-production sign-off

- [ ] Two full cluster builds from bare metal, from git, by someone who isn't the author
- [ ] One control-plane version upgrade, one node-image rollout, both within a window
- [ ] One etcd restore, practised, timed
- [ ] One decommission-and-reassign cycle for a host
- [ ] One failure injected per class above, and the runbook followed
- [ ] Alerts fire for a stuck provision (test with a deliberately bad BMC password)
