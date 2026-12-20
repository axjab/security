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
		echo "== $$t"; \
		case $$t in *.py) run=python3 ;; *) run=sh ;; esac; \
		$$run "$$t" || { echo "FAIL $$t"; status=1; }; \
	done; \
	exit $$status

.PHONY: doctor
doctor: ## Check this machine's FIDO sudo setup (read-only)
	@sh tools/doctor
