# playwright-slim-ci - local build, test, lint and benchmark.
#
#   make build test            # build both variants for your machine and smoke-test them
#   make build-node PLAYWRIGHT_VERSION=1.66.0
#   make lint
#   make benchmark             # published GHCR image vs. official image
#   make benchmark-local       # your local build (make build-node first) vs. official image

SHELL := /usr/bin/env bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

PLAYWRIGHT_VERSION ?= $(shell curl -fsSL https://registry.npmjs.org/playwright/latest | sed -E 's/.*"version":"([^"]+)".*/\1/')
IMAGE     ?= playwright-slim-ci
PUBLISHED_IMAGE ?= ghcr.io/raviteja-doppalapudi/playwright-slim-ci
TAG       ?= v$(PLAYWRIGHT_VERSION)
NODE_IMAGE   := $(IMAGE):$(TAG)
PYTHON_IMAGE := $(IMAGE):$(TAG)-python
PLATFORM  ?= linux/$(shell uname -m | sed -e 's/x86_64/amd64/' -e 's/aarch64/arm64/')
SHM_SIZE  ?= 64m
BUILD_ARGS ?=

BUILD_DATE := $(shell date -u +%Y-%m-%dT%H:%M:%SZ)
VCS_REF    := $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)

DOCKER_BUILD = docker buildx build --load --platform $(PLATFORM) \
	--build-arg PLAYWRIGHT_VERSION=$(PLAYWRIGHT_VERSION) \
	--build-arg BUILD_DATE=$(BUILD_DATE) \
	--build-arg VCS_REF=$(VCS_REF) \
	$(BUILD_ARGS)

# Smoke tests run exactly like CI: non-root, constrained /dev/shm, tests read-only.
SMOKE_RUN = docker run --rm --platform $(PLATFORM) --shm-size=$(SHM_SIZE) \
	-v "$(CURDIR)/tests:/tests:ro"

.PHONY: help
help: ## Show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "} {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'
	@echo
	@echo "  PLAYWRIGHT_VERSION=$(PLAYWRIGHT_VERSION) PLATFORM=$(PLATFORM) IMAGE=$(IMAGE)"

.PHONY: build build-node build-python
build: build-node build-python ## Build both variants for PLATFORM

build-node: ## Build the Node.js image
	$(DOCKER_BUILD) -f docker/Dockerfile.node -t $(NODE_IMAGE) .

build-python: ## Build the Python image
	$(DOCKER_BUILD) -f docker/Dockerfile.python -t $(PYTHON_IMAGE) .

.PHONY: test test-node test-python doctor
test: test-node test-python ## Smoke-test both variants (64 MB /dev/shm, non-root)

test-node: ## Smoke-test the Node.js image
	$(SMOKE_RUN) $(NODE_IMAGE) node /tests/smoke-test.mjs

test-python: ## Smoke-test the Python image
	$(SMOKE_RUN) $(PYTHON_IMAGE) python /tests/smoke-test.py

doctor: ## Print the diagnostic report of the Node.js image
	docker run --rm $(NODE_IMAGE) doctor

.PHONY: size
size: ## Show unpacked size of the local images
	@for i in $(NODE_IMAGE) $(PYTHON_IMAGE); do \
	  docker image inspect $$i >/dev/null 2>&1 || continue; \
	  printf '%-50s %s\n' $$i "$$(docker run --rm --entrypoint '' $$i du -sxh / 2>/dev/null | cut -f1)"; \
	done

.PHONY: lint lint-docker lint-shell lint-actions
lint: lint-docker lint-shell lint-actions ## Run hadolint, shellcheck and actionlint (via Docker)

lint-docker:
	docker run --rm -v "$(CURDIR):/src:ro" -w /src hadolint/hadolint hadolint docker/Dockerfile.node docker/Dockerfile.python

lint-shell:
	docker run --rm -v "$(CURDIR):/mnt:ro" -w /mnt koalaman/shellcheck:stable docker/entrypoint.sh scripts/check-upstream.sh scripts/benchmark.sh

lint-actions:
	docker run --rm -v "$(CURDIR):/repo:ro" -w /repo rhysd/actionlint:latest -color

.PHONY: benchmark benchmark-local check-upstream
benchmark: ## Compare the published image with mcr.microsoft.com/playwright (size, pull, launch)
	PLAYWRIGHT_VERSION=$(PLAYWRIGHT_VERSION) SLIM_IMAGE=$${SLIM_IMAGE:-$(PUBLISHED_IMAGE):$(TAG)} PLATFORM=$(PLATFORM) scripts/benchmark.sh

benchmark-local: ## Same, for the locally built image (no registry size or pull time)
	PLAYWRIGHT_VERSION=$(PLAYWRIGHT_VERSION) SLIM_IMAGE=$(NODE_IMAGE) SKIP_PULL=1 PLATFORM=$(PLATFORM) scripts/benchmark.sh

check-upstream: ## Show which Playwright versions still need an image
	scripts/check-upstream.sh

.PHONY: clean
clean: ## Delete the locally built images
	-docker image rm $(NODE_IMAGE) $(PYTHON_IMAGE)
