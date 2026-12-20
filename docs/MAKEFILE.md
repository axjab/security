# How the Makefile works

A primer for this repository's `Makefile`, written for someone new to Make.

## What Make is

`make` reads a file called `Makefile` and runs named commands for you. Each
name is a **target**. You type `make <target>`, and Make runs that target's
commands. Typing just `make` runs the default target.

Make was built to compile programs and only rebuild what changed. Here it is
used for something simpler: one place to find the commands you run on this
repo (test, check, install, and so on), so neither humans nor agents have to
remember them.

## Anatomy of a rule

```make
target: prerequisites ## description
	command
	another command
```

- **target**: the name you type after `make`.
- **prerequisites** (optional): other targets that must run first.
  `test: check` means "run `check`, then `test`".
- **commands**: shell lines run in order. **They must start with a tab
  character, not spaces.** This is Make's most famous trap: spaces produce
  `missing separator. Stop.`
- If any command fails (non-zero exit), Make stops right there.

Each command line runs in its **own** shell. A `cd` on one line is forgotten
by the next. Join lines with `&&` or a trailing `\` when they belong together.

## Our Makefile, line by line

```make
.DEFAULT_GOAL := help
```

Plain `make` runs `help`. Without this, Make runs the first target in the
file.

```make
.PHONY: help
```

Tells Make that `help` is a command name, not a file. Make normally treats a
target as a file to build, and skips it if a file of that name already exists.
`.PHONY` prevents that. Every target in this repo is phony.

```make
help: ## Show available commands
```

The `## text` part is our own convention, not Make syntax. Make sees it as a
comment. The `help` target searches for these comments to build its list, so
a new target documents itself by adding `## description` to its line.

```make
	@echo "Usage: make <target>"
```

Make normally prints each command before running it. A leading `@` hides the
command and shows only its output.

```make
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | \
		awk -F ':.*## ' '{ printf "  %-10s %s\n", $$1, $$2 }'
```

- `$(MAKEFILE_LIST)` is a built-in variable holding the Makefile's own path.
  `grep` finds every line shaped like `name: ... ## description`.
- `awk` splits each line at `: ... ##` and prints the name and description
  in two columns.
- `$$1` is written with two dollar signs because Make uses `$` for its own
  variables. `$$` passes a literal `$` through to the shell.
- The trailing `\` continues the command on the next line, so `grep` and
  `awk` run in the same shell.

## Variables, in brief

```make
NAME := value      # set once
$(NAME)            # use it
```

Variables can be overridden from the command line: `make test NAME=other`.
We will use these later, for example for paths.

## Trying it

```sh
make          # same as make help
make help
make -n help  # dry run: print the commands without running them
```

## Adding a target

```make
.PHONY: hello
hello: ## Say hello
	@echo hello
```

It then appears in `make help` automatically.
