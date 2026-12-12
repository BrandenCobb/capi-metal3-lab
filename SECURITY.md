# Security policy

## Scope

This repository contains **documentation, shell scripts, and Kubernetes manifests** — no services, no hosted endpoints. The realistic security concerns are:

1. **Committed credentials.** BMC passwords, kubeconfigs, and tokens must never enter git history.
2. **Manifests that weaken a cluster** — privileged containers, hostPath mounts, permissive RBAC, or plaintext TLS in anything a user might copy directly into production.
3. **Scripts that run destructive operations without confirmation.**

## How this repo handles credentials

- `env/variables.env` and `cluster/hosts.env` are gitignored. The committed `*.example` files contain placeholders only (`changeme`, `REPLACE_ME`).
- `rendered/` is gitignored — it can contain rendered BMC secrets and kubeconfigs.
- CI runs a `secrets` job that fails the build on anything resembling a committed credential, and a `validate` job that lints every manifest.

If you find a real credential in this repository or its history, **treat it as compromised and report it** — do not open a public issue describing it.

## Reporting

For anything sensitive, email **brandencobb@gmail.com** with `capi-metal3-lab security` in the subject rather than filing an issue. Include the file, the commit, and what the exposure is. Expect an acknowledgement within a few days; this is a personal lab maintained by one person, not a staffed project.

For non-sensitive issues — a manifest that's wrong, a script that could delete more than it says — open a regular issue.

## Deliberate non-goals

This repo does **not** ship:

- An Ironic deployment (see `docs/03-metal3-install.md` for why, and use the Ironic Standalone Operator)
- Credential management. Bring your own secrets store (SOPS/age, External Secrets, Vault)
- Hardened production defaults. `docs/08-production-readiness.md` lists the gates; meeting them is your work, in your environment

## Supported versions

Security fixes here mean corrections to documentation and scripts. The **last two minor releases** of the pinned component set (`docs/06-upgrades.md`) are what the guidance targets. Older pins may be described accurately but are not maintained.
