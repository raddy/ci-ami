REGION  ?= ap-northeast-1
PROFILE ?= sorcery-main
ALLOW_DIRTY ?= 0

DATE        := $(shell date -u +%Y%m%d)
BUILD_STAMP := $(shell date -u +%Y%m%dT%H%M%SZ)
GIT_SHA     := $(shell git rev-parse --short=12 HEAD)
TREE_STATE  := $(shell test -z "$$(git status --porcelain)" && echo clean || echo dirty)

VERSION := $(if $(filter clean,$(TREE_STATE)),$(DATE)-$(GIT_SHA),$(BUILD_STAMP)-$(GIT_SHA)-dirty)
PACKER  := packer/ci-runner.pkr.hcl
VARS    := -var region=$(REGION) -var profile=$(PROFILE) -var git_sha=$(GIT_SHA) -var version=$(VERSION)

.PHONY: init fmt validate build require-clean

init:
	packer init packer

fmt:
	packer fmt -recursive packer

validate:
	packer validate $(VARS) $(PACKER)

build: require-clean
	packer build $(VARS) $(PACKER)

require-clean:
	@if [ "$(ALLOW_DIRTY)" != "1" ] && [ "$(TREE_STATE)" != "clean" ]; then \
	  printf '%s\n' "working tree is dirty; commit, or run with ALLOW_DIRTY=1"; \
	  exit 1; \
	fi
