# Entry point for working on this repository. See docs/MAKEFILE.md.

.DEFAULT_GOAL := help

.PHONY: help
help: ## Show available commands
	@echo "Usage: make <target>"
	@echo
	@echo "Targets:"
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | \
		awk -F ':.*## ' '{ printf "  %-10s %s\n", $$1, $$2 }'

.PHONY: test
test: ## Run offline tests (read-only; no sudo or key needed)
	@status=0; \
	for t in tests/test_*.py tests/test_*.sh; do \
		[ -e "$$t" ] || continue; \
		echo "== $$t"; \
		case $$t in *.py) run=python3 ;; *) run=sh ;; esac; \
		$$run "$$t" || { echo "FAIL $$t"; status=1; }; \
	done; \
	exit $$status

# The Go fido-auth (cmd/fido-auth): one static binary, standard library only.
# GOTOOLCHAIN=local: never download a Go toolchain; use the installed one.
BUILD_DIR ?= build
GO        ?= go

.PHONY: build
build: ## Build the Go fido-auth into build/ (needs go; nothing is installed)
	@mkdir -p "$(BUILD_DIR)" 2>/dev/null || { \
		echo "Cannot create $(BUILD_DIR) (read-only checkout?)." >&2; \
		echo "Build elsewhere, e.g.: make install BUILD_DIR=/tmp/build" >&2; \
		exit 1; }
	@CGO_ENABLED=0 GOTOOLCHAIN=local $(GO) build -trimpath -buildvcs=false \
		-ldflags='-s -w' -o "$(BUILD_DIR)/fido-auth" ./cmd/fido-auth
	@echo "Built $(BUILD_DIR)/fido-auth"

# SUDO can be overridden, e.g. `make install SUDO=echo` to only show the commands.
SUDO ?= sudo

# Disposable test container. ENGINE=podman also works; RUN_AS=root for a root shell.
ENGINE ?= docker
IMAGE  ?= security-fido-test
RUN_AS ?= tester

.PHONY: shell container
container: shell  # old name, kept as an alias
shell: ## Open a throwaway Debian 13 shell (RUN_AS=root for root; password: tester)
	$(ENGINE) build -q -t $(IMAGE) tools/container
	@# The shell's exit code is that of your last command; ignore it.
	@# 125-127 mean the engine itself failed to start the container.
	$(ENGINE) run --rm -it --hostname fido-test --user $(RUN_AS) \
		-v "$(CURDIR)":/src:ro $(IMAGE); \
	code=$$?; [ $$code -lt 125 ] || exit $$code

.PHONY: doctor
doctor: ## Check this machine's FIDO sudo setup (read-only; V=1 for every check)
	@# Problems are already listed; don't add Make's "Error 1" line.
	@# Scripts that need the exit code run `sh tools/doctor` directly.
	@sh tools/doctor $(if $(V),-v) || true

# ROOT=DIR works on a fake root instead of /, e.g. `make install SUDO= ROOT=/tmp/x`.
# Only a ROOT typed on the command line counts: Make also turns environment
# variables into Make variables, and a stray ROOT in your shell must not
# silently redirect a real install.
FAKE_ROOT := $(if $(filter command line,$(origin ROOT)),$(ROOT))

.PHONY: install
install: ## Install missing packages, build fido-auth, install the FIDO PAM files (uses sudo; never edits /etc/pam.d/sudo)
	@# 0. Is sudo itself broken (fido included but missing)? Then stop and
	@#    explain: sudo can't repair sudo. Read-only, needs no sudo.
	@[ -n "$(FAKE_ROOT)" ] || sh tools/doctor --check-lockout
	@# 1. Packages: the ones doctor reports missing, plus golang-go if there
	@#    is no Go to build with; apt asks first. Skipped for a fake root:
	@#    packages are system-wide.
	@if [ -n "$(FAKE_ROOT)" ]; then \
		echo "Dependencies: skipped (fake root)"; \
	else \
		pkgs=$$(sh tools/doctor --missing-packages) || exit 1; \
		command -v $(GO) >/dev/null 2>&1 || pkgs="$${pkgs:+$$pkgs }golang-go"; \
		if [ -z "$$pkgs" ]; then \
			echo "Dependencies: all installed"; \
		else \
			echo "Dependencies: installing $$pkgs"; \
			$(SUDO) apt-get install $$pkgs || exit 1; \
		fi; \
	fi
	@# 2. Build fido-auth as you, not as root.
	@$(MAKE) --no-print-directory build
	@# 3. The files. Not reached if apt-get or the build failed.
	@$(SUDO) sh tools/install --auth "$(abspath $(BUILD_DIR))/fido-auth" \
		$(if $(FAKE_ROOT),--root "$(FAKE_ROOT)")

.PHONY: uninstall
uninstall: ## Remove the FIDO PAM files (uses sudo; refuses while anything includes fido)
	@$(SUDO) sh tools/uninstall $(if $(FAKE_ROOT),--root "$(FAKE_ROOT)")
