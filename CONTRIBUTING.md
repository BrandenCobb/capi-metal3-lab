# Contributing

This is a personal lab, maintained by one person. Contributions are welcome but the bar is "does this make the guide correct for someone running it," not "does this add a feature."

## The most useful thing you can send

**A hardware report.** Something like:

> Provisioned on 3× Dell R6515 with iDRAC9 firmware 7.10, `redfish-virtualmedia`.
> Inspection took 4m10s. Cleaning failed once with a foreign RAID config.
> Your `docs/04` step 3 was accurate; the `rootDeviceHints` in `docs/02` needed WWN, not device name.

That is worth more than any code change, because it's the one thing this repo can't generate for itself.

## Before opening an issue

1. Check `docs/07-troubleshooting.md` — the failure you hit is probably catalogued with a fix.
2. Confirm which versions you ran. Metal3 moves fast; a report without versions can't be reproduced.
3. Run `./scripts/50-verify.sh` and include the output. It captures BMH states, stuck machines, and controller health in one shot.

## Reporting a bug

Include:

- Versions: CAPI, CAPM3, BMO, Ironic, Kubernetes, `clusterctl`
- Path A (emulated) or Path B (real hardware), and hardware model + BMC firmware if B
- The `BareMetalHost` state and `status.errorMessage`
- `ironic-conductor` logs around the failure, and `ironic node-console` output if provisioning stalled
- What you expected vs. what happened

Please redact IPs, MACs, hostnames, and credentials. `10.x`, `192.168.x`, and `aa:bb:cc:*` placeholders are fine and make the report easier to read.

## Pull requests

- **Docs corrections**: send them. If a command didn't work as written, that's a bug in the guide.
- **New manifests or scripts**: open an issue first so we can agree on scope. The repo deliberately does not vendor Ironic or a credential-management stack; PRs adding either will be declined with thanks.
- **Things to leave alone**: the version matrix in `docs/06` follows upstream support policy, not "latest available." Please don't bump pins in isolation — a bump is a change to a compatibility claim and needs the reasoning attached.

Conventions that CI enforces:

- `yamllint -c .yamllint.yml .`
- `shellcheck scripts/*.sh`
- `kubeconform -strict -ignore-missing-schemas` over `cluster/`
- No committed credentials (the `secrets` job greps for them)

Run `make validate` before pushing; it's the same gate.

## Style

- Numbered, verb-first script names. A script that only renders must say so and must not apply.
- Claims about Metal3 behaviour carry a version, always.
- If you assert something you didn't verify, say so explicitly — that's the convention this repo is built on.

## No code of conduct file

The expectation is simply: be accurate, be direct, don't be a jerk. Anything else goes without saying.
