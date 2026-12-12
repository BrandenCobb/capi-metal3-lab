.PHONY: help check mgmt providers hosts cluster verify validate teardown clean

SHELL := /usr/bin/env bash
REPO  := $(shell pwd)

help:
	@echo "capi-metal3-lab"
	@echo ""
	@echo "  make check      verify toolchain + provider availability (read-only)"
	@echo "  make mgmt       create the kind management cluster"
	@echo "  make providers  install cert-manager, CAPI, kubeadm, Metal3"
	@echo "  make hosts      render BareMetalHost manifests (prompts before apply)"
	@echo "  make cluster    render workload cluster manifests (never applies)"
	@echo "  make verify     print lab health report (read-only)"
	@echo "  make validate   yamllint + shellcheck + kubeconform"
	@echo "  make teardown   delete the lab (prompts twice)"
	@echo "  make clean      remove rendered/ artefacts"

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

verify:
	@./scripts/50-verify.sh

validate:
	@echo "== yamllint =="
	@yamllint -c .yamllint.yml .
	@echo "== shellcheck =="
	@shellcheck scripts/*.sh
	@echo "== kubeconform (skip missing CRD schemas) =="
	@find cluster -name '*.yaml' -print0 \
	  | xargs -0 kubeconform -strict -ignore-missing-schemas -summary \
	      -schema-location default \
	      -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

teardown:
	@./scripts/99-teardown.sh

clean:
	@rm -rf rendered/
	@echo "rendered/ removed."