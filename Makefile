SHELL := /bin/bash

# Every shell file: the CLI, its libraries, the tmux entry point, and the test
# suites with their helpers.
SHELL_FILES = $(wildcard bin/pigeon pigeon.tmux) \
	$(shell find lib tests -type f \( -name '*.sh' -o -name '*.bash' -o -name '*.bats' \) 2>/dev/null | LC_ALL=C sort)

# Extra flags for bats, e.g. BATS_FLAGS='--filter precedence' or '--verbose-run'.
BATS_FLAGS ?=
# Alpine 3.22 has tmux 3.5a, the oldest the suites pass on; bash:3.2 alone moves
# to each new Alpine, and its tmux with it.
BASH32_IMAGE := bash:3.2-alpine3.22

.DEFAULT_GOAL := help

.PHONY: help
help: ## Display this help
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z0-9_\/-]+:.*?## / {printf "\033[36m%-14s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

# A missing tool fails the target: an empty suite must not pass because
# nothing could run it.
.PHONY: test
test: ## Run the bats suites; each test gets its own tmux server
	@command -v bats >/dev/null || { echo "make test: bats is not installed (pacman -S bats; brew install bats-core)" >&2; exit 1; }
	@if [ -z "$$(find tests -name '*.bats' 2>/dev/null)" ]; then \
		echo "$$(bats --version): no test suites yet"; \
	else \
		bats $(BATS_FLAGS) tests; \
	fi

.PHONY: lint
lint: ## shellcheck every shell file
	@command -v shellcheck >/dev/null || { echo "make lint: shellcheck is not installed (pacman -S shellcheck; brew install shellcheck)" >&2; exit 1; }
	@if [ -z "$(strip $(SHELL_FILES))" ]; then \
		echo "shellcheck $$(shellcheck --version | sed -n 's/^version: //p'): no shell files yet"; \
	else \
		shellcheck $(SHELL_FILES) && echo "shellcheck: $(words $(SHELL_FILES)) files clean"; \
	fi

.PHONY: test-bash32
test-bash32: ## Run the suites under bash 3.2, in the bash:3.2 container (needs docker)
	docker run --rm -v "$(CURDIR)":/src:ro -w /src $(BASH32_IMAGE) sh -euc '\
		apk add --quiet --no-cache tmux jq curl procps bats git >/dev/null 2>&1 || { echo "apk add failed" >&2; exit 1; }; \
		bash --version | head -1; tmux -V; \
		if [ -z "$$(find tests -name "*.bats" 2>/dev/null)" ]; then echo "no test suites yet"; else bats tests; fi'

.PHONY: test-pi
test-pi: ## Test the Pi extension: unit tests, then a real Pi with a faux model (needs node and pi)
	node --disable-warning=MODULE_TYPELESS_PACKAGE_JSON integrations/pi/test/unit.mjs
	node --disable-warning=MODULE_TYPELESS_PACKAGE_JSON integrations/pi/test/run.mjs

.PHONY: test-opencode
test-opencode: ## Test the OpenCode plugin against a fake TUI plugin context (needs node)
	node --preserve-symlinks --disable-warning=MODULE_TYPELESS_PACKAGE_JSON integrations/opencode/test/unit.mjs

.PHONY: test-maki
test-maki: ## Test the maki package: unit tests, then a real maki with a stub model (needs lua, node and maki)
	lua integrations/maki/test/unit.lua
	node integrations/maki/test/run.mjs

.PHONY: mutate
mutate: ## Break each rule once and check that its tests go red (needs python3, node and lua)
	python3 tests/mutate.py

.PHONY: check
check: lint test ## lint, then test
