# Entry point for working on this repository. See docs/MAKEFILE.md.

.DEFAULT_GOAL := help

.PHONY: help
help: ## Show available commands
	@echo "Usage: make <target>"
	@echo
	@echo "Targets:"
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | \
		awk -F ':.*## ' '{ printf "  %-10s %s\n", $$1, $$2 }'
