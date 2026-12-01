REGION  ?= ap-northeast-1
PROFILE ?= sorcery-main
ALLOW_DIRTY ?= 0
KEEP    ?= 2
DRY_RUN ?= 0

BUILD_STAMP := $(shell date -u +%Y%m%dT%H%M%SZ)
GIT_SHA     := $(shell git rev-parse --short=12 HEAD)
TREE_STATE  := $(shell test -z "$$(git status --porcelain)" && echo clean || echo dirty)

VERSION := $(if $(filter clean,$(TREE_STATE)),$(BUILD_STAMP)-$(GIT_SHA),$(BUILD_STAMP)-$(GIT_SHA)-dirty)
PACKER  := packer/ci-runner.pkr.hcl
VARS    := -var region=$(REGION) -var profile=$(PROFILE) -var git_sha=$(GIT_SHA) -var version=$(VERSION)

SHELL := /usr/bin/env bash

define RUN_PACKER
	@set -euo pipefail; \
	mapfile -t lines < <(grep -E '^RUNNER_VERSION=' scripts/provision.sh); \
	[ "$${#lines[@]}" -eq 1 ] || { echo "expected exactly 1 RUNNER_VERSION= line in scripts/provision.sh" >&2; exit 1; }; \
	ver="$${lines[0]#RUNNER_VERSION=}"; \
	[[ "$$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$$ ]] || { echo "invalid RUNNER_VERSION: $$ver" >&2; exit 1; }; \
	packer $(1) $(VARS) -var actions_runner="$$ver" $(PACKER)
endef

.PHONY: init fmt validate build bump prune require-clean

init:
	packer init packer

fmt:
	packer fmt -recursive packer

validate:
	$(call RUN_PACKER,validate)

build: require-clean
	$(call RUN_PACKER,build)

bump:
	./scripts/bump-runner.sh

prune:
	./scripts/prune-amis.sh "$(REGION)" "$(PROFILE)" "$(KEEP)" "$(DRY_RUN)"

require-clean:
	@if [ "$(ALLOW_DIRTY)" != "1" ] && [ "$(TREE_STATE)" != "clean" ]; then \
	  printf '%s\n' "working tree is dirty; commit, or run with ALLOW_DIRTY=1"; \
	  exit 1; \
	fi
