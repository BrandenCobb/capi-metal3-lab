.PHONY: help verify-all versions versions-update versions-check emu-up emu-sushy emu-ironic emu-bmh emu-provision emu-deprovision emu-cycle emu-status emu-down contract check mgmt providers hosts cluster clusterclass verify validate secrets teardown clean

SHELL := /usr/bin/env bash
REPO  := $(shell pwd)

help:
	@echo "capi-metal3-lab"
	@echo ""
	@echo "  make versions        resolve the newest *proven* provider set, report drift"
	@echo "  make versions-update rewrite env/versions.lock.json (commit it)"
	@echo "  make versions-check  fail on drift or a stale lock (CI gate)"
	@echo "  make emu-up          Path A: libvirt network, pool, 3 UEFI VMs"
	@echo "  make emu-sushy       redfish endpoint (sushy-tools) on the kind network"
	@echo "  make emu-ironic      IPA images + Ironic + httpd"
	@echo "  make emu-bmh         register the VMs as BareMetalHosts"
	@echo "  make emu-provision   deploy an image to the first host (default: cirros)"
	@echo "  make emu-deprovision remove spec.image, wait for available"
	@echo "  make emu-cycle       provision -> deprovision -> provision (the real test)"
	@echo "  make emu-status      show BMH state and the Ironic endpoint"
	@echo "  make emu-down        delete the VMs, network and containers"
	@echo "  make contract        install locked CRDs in a throwaway kind cluster, then dry-run every manifest"
	@echo "  make check      verify toolchain + provider availability (read-only)"
	@echo "  make mgmt       create the kind management cluster"
	@echo "  make providers  install cert-manager, CAPI, kubeadm, Metal3"
	@echo "  make hosts      render BareMetalHost manifests (prompts before apply)"
	@echo "  make cluster    render workload cluster manifests (never applies)"
	@echo "  make clusterclass  render the ClusterClass, dry-run it, then prompt before apply"
	@echo "  make verify     print lab health report (read-only)"
	@echo "  make validate   yamllint + shellcheck + kubeconform + secret scan"
	@echo "  make secrets    scan committed files for real-looking credentials"
	@echo "  make teardown   delete the lab (prompts twice)"
	@echo "  make clean      remove rendered/ artefacts"

versions:
	@./scripts/05-resolve-versions.sh

versions-update:
	@./scripts/05-resolve-versions.sh --update

versions-check:
	@./scripts/05-resolve-versions.sh --check

emu-up:
	@./scripts/15-emulated-hosts.sh up

emu-sushy:
	@./scripts/15-emulated-hosts.sh sushy

emu-ironic:
	@./scripts/15-emulated-hosts.sh ironic

emu-bmh:
	@./scripts/15-emulated-hosts.sh bmh

emu-provision:
	@./scripts/15-emulated-hosts.sh provision

emu-deprovision:
	@./scripts/15-emulated-hosts.sh deprovision

emu-cycle:
	@./scripts/15-emulated-hosts.sh cycle

emu-status:
	@./scripts/15-emulated-hosts.sh status

emu-down:
	@./scripts/15-emulated-hosts.sh down

contract:
	@./scripts/55-crd-contract.sh

verify-all: versions-check validate verify

check:
	@./scripts/00-check-prereqs.sh

mgmt:
	@./scripts/10-create-kind-mgmt.sh

providers:
	@./scripts/20-install-providers.sh

hosts:
	@./scripts/30-register-hosts.sh

cluster:
	@./scripts/40-generate-cluster.sh

clusterclass:
	@./scripts/45-apply-clusterclass.sh

verify:
	@./scripts/50-verify.sh

validate:
	@echo "== yamllint =="
	@yamllint -c .yamllint.yml .
	@echo "== shellcheck =="
	@shellcheck -x scripts/*.sh
	@echo "== kubeconform (skip missing CRD schemas) =="
	@find cluster -name '*.yaml' ! -name '*-values.yaml' -print0 \
	  | xargs -0 kubeconform -strict -ignore-missing-schemas -summary \
	      -schema-location default \
	      -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
	@echo "== committed-credential scan =="
	@./scripts/60-secret-scan.sh

secrets:
	@./scripts/60-secret-scan.sh

teardown:
	@./scripts/99-teardown.sh

clean:
	@rm -rf rendered/
	@echo "rendered/ removed."
