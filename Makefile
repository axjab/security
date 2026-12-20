# Entry point for working on this repository. See docs/MAKEFILE.md.

.DEFAULT_GOAL := help

.PHONY: help
help: ## Show available commands
	@tools/help $(MAKEFILE_LIST)

.PHONY: test tests
tests: test  # alias, for the plural habit
test: ## Run offline tests (read-only; no sudo or key needed)
	@status=0; \
	for t in tests/test_*.py tests/test_*.sh; do \
		[ -e "$$t" ] || continue; \
		echo "== $$t"; \
		case $$t in *.py) run=python3 ;; *) run=sh ;; esac; \
		$$run "$$t" || { echo "FAIL $$t"; status=1; }; \
	done; \
	exit $$status

# The Go fido-auth (fido-auth/): one static binary, standard library only.
# GOTOOLCHAIN=local: never download a Go toolchain; use the installed one.
BUILD_DIR ?= build
GO        ?= go

.PHONY: build
build: ## Build the Go fido-auth into build/ (needs go; nothing is installed)
	@mkdir -p "$(BUILD_DIR)" 2>/dev/null || { \
		echo "Cannot create $(BUILD_DIR) (read-only checkout?)." >&2; \
		echo "Build elsewhere, e.g.: make install BUILD_DIR=/tmp/build" >&2; \
		exit 1; }
	@# tools/spin animates on a terminal; elsewhere it just runs the command.
	@sh tools/spin "Building fido-auth" env CGO_ENABLED=0 GOTOOLCHAIN=local \
		$(GO) build -C fido-auth -trimpath -buildvcs=false \
		-ldflags='-s -w' -o "$(abspath $(BUILD_DIR))/fido-auth" .
	@echo "Built $(BUILD_DIR)/fido-auth"

# SUDO can be overridden, e.g. `make install SUDO=echo` to only show the commands.
SUDO ?= sudo

# Disposable test container. ENGINE=podman also works; RUN_AS=root for a root shell.
ENGINE ?= docker
IMAGE  ?= security-fido-test
RUN_AS ?= tester
FIDO2_TOKEN ?= fido2-token

.PHONY: shell container
container: shell  # old name, kept as an alias
shell: ## Open a throwaway Debian 13 shell with your FIDO keys (plug them in first; RUN_AS=root for root; password: tester)
	@sh tools/spin "Building the test image" $(ENGINE) build -q -t $(IMAGE) tools/container
	@# Every FIDO key on the host goes in (--device). The image's entrypoint
	@# gives RUN_AS access to them, then becomes RUN_AS.
	@# The shell's exit code is that of your last command; ignore it.
	@# Only 125-127 mean the engine itself failed (130 = Ctrl+C in the shell).
	@devs=; \
	if ! command -v $(FIDO2_TOKEN) >/dev/null 2>&1; then \
		echo "fido2-token is not installed on this host (make install installs it): no keys in the container"; \
	else \
		devs=$$($(FIDO2_TOKEN) -L 2>/dev/null | sed -n 's|^\(/dev/hidraw[0-9]*\):.*|\1|p' | tr '\n' ' '); \
		devs=$${devs% }; \
		if [ -n "$$devs" ]; then echo "FIDO keys for the container: $$devs"; \
		else echo "No FIDO key found on this host: plug it in, then run make shell again"; fi; \
	fi; \
	$(ENGINE) run --rm -it --hostname fido-test -e RUN_AS=$(RUN_AS) \
		$$(for d in $$devs; do printf ' --device %s' "$$d"; done) \
		-v "$(CURDIR)":/src:ro $(IMAGE); \
	code=$$?; case $$code in 125|126|127) exit $$code ;; esac

# DEV=/dev/hidrawN picks a key for make hosts when several are plugged in.
DEV ?=

.PHONY: keys hosts
keys: ## List the FIDO keys plugged in (read-only)
	@FIDO2_TOKEN=$(FIDO2_TOKEN) sh tools/hosts keys

hosts: ## List the hosts with a passkey on the plugged-in key (read-only; asks for the key's PIN; DEV= to pick a key)
	@FIDO2_TOKEN=$(FIDO2_TOKEN) sh tools/hosts hosts $(DEV)

.PHONY: doctor
doctor: ## Check this machine's FIDO sudo setup (read-only; uses sudo to read the key list; V=1 for every check)
	@# Through sudo, so root-only files (the key list) can be read. Doctor
	@# must work exactly when sudo does not, so: no sudo when already root or
	@# SUDO= is given; never tried when sudo is locked out (doctor reports
	@# that); and if sudo -v fails or is declined, run without it.
	@# sudo -v first: a failed sudo and "doctor found problems" both exit 1.
	@# Problems are already listed; don't add Make's "Error 1" line.
	@# Scripts that need the exit code run `sh tools/doctor` directly.
	@args='$(if $(V),-v )--build-dir $(abspath $(BUILD_DIR))'; \
	if [ "$$(id -u)" -eq 0 ] || [ -z "$(SUDO)" ]; then \
		sh tools/doctor $$args; \
	elif sh tools/doctor --check-lockout 2>/dev/null && $(SUDO) -v; then \
		$(SUDO) sh tools/doctor $$args; \
	else \
		echo '(sudo is not available: checking without it, so root-only files may be hidden)'; \
		sh tools/doctor $$args; \
	fi; true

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

# make enroll: register a key for you. pamu2fcfg runs as you (the key must be
# plugged in, and you touch it); tools/enroll adds its one line to
# /etc/u2f_mappings via sudo. ENROLL_USER=name registers for someone else.
PAMU2FCFG ?= pamu2fcfg
ENROLL_USER ?=

.PHONY: enroll
enroll: ## Register a FIDO key for you in /etc/u2f_mappings (touch it when it blinks; uses sudo)
	@[ -n "$(FAKE_ROOT)" ] || sh tools/doctor --check-lockout
	@command -v $(PAMU2FCFG) >/dev/null 2>&1 || { \
		printf '%s\n\n' "pamu2fcfg is not installed: run make install first (it installs it)" >&2; exit 1; }
	@user=$(if $(ENROLL_USER),$(ENROLL_USER),$${SUDO_USER:-$$(id -un)}); \
	echo "Registering a key for $$user on $$(hostname). Touch your key when it blinks..."; \
	line=$$($(PAMU2FCFG) -u "$$user") || { \
		printf '%s\n\n' "pamu2fcfg failed. Is the key plugged in?" >&2; exit 1; }; \
	printf '%s\n' "$$line" | $(SUDO) sh tools/enroll \
		$(if $(FAKE_ROOT),--root "$(FAKE_ROOT)") "$$user"

.PHONY: uninstall
uninstall: ## Remove the FIDO PAM files (uses sudo; refuses while anything includes fido)
	@$(SUDO) sh tools/uninstall $(if $(FAKE_ROOT),--root "$(FAKE_ROOT)")
