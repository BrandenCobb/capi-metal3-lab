# 12 — Versions: latest proven, never stale

Hand-pinned versions go stale. Floating tags break the provider pairing without telling you. This repo resolves a **proven set** at install time, records it, and installs only that.

## What "proven" means

1. **GA only** — no `-rc`, `-beta`, `-alpha`, no drafts.
2. **Paired** — CAPM3 minor == CAPI minor; BMO and IPAM minor == CAPM3 minor. Today that means CAPI `v1.14.5` with CAPM3 `v1.14.3`, even though CAPI `v1.15.0` is GA: Metal3 `v1.15.0` is still a release candidate.
3. **Digest-pinned** — the release manifest that gets applied is hashed, so "same version" means the same bytes, not the same tag.

## Three commands

```bash
make versions          # resolve upstream, report drift against the lock
make versions-update   # rewrite env/versions.lock.json (commit it)
make versions-check    # CI: fail on drift, or a lock older than MAX_AGE_DAYS (30)
```

Installs read `rendered/versions.env`, generated from the lock. `env/versions.lock.json` is committed; `rendered/` is not. Drift is reported, never applied automatically.

The `held_back` block in the lock is the interesting part: it records what was newer and why it was rejected. Read it before every bump.

## The gate that makes it "proven"

The resolver proves compatibility by declaration. It does not prove the set works on your hardware. So:

**resolve → bump on a branch → provision one canary → validation job passes → roll one failure domain → merge.**

A lock bump merged without a canary result is a guess with a commit message.

## Node images follow the same rule

- Digest-addressed URLs only. `:latest` in a provisioning path is an unreproducible node.
- Images are rebuilt per lock, never reused across locks — an image embeds a kubeadm and driver version.
- Old images get retired. Every image kept "just in case" is a kernel nobody is patching.

Renovate/Dependabot can tell you something moved. They cannot encode the pairing rule, so they cannot make this decision.
