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
	@tools/help $(MAKEFILE_LIST)
```

Make normally prints each command before running it. A leading `@` hides the
command and shows only its output.

- `$(MAKEFILE_LIST)` is a built-in variable holding the Makefile's own path.
- `tools/help` finds every line shaped like `name: ... ## description` and
  prints the names in one column and the descriptions beside them.
- It fits the terminal: the width comes from `COLUMNS` or `tput cols`,
  capped at 80, and long descriptions wrap under their own column. Try
  `COLUMNS=40 make`.
- Notes in parentheses at the end of a description, such as
  `(uses sudo; never edits /etc/pam.d/sudo)`, become one `- ` line per
  `;`-separated note.
- Names are bold and notes dim, but only on a terminal; piped output, and
  any output with `NO_COLOR` set, is plain text.

### The `test` target

```make
test: ## Run offline tests (read-only; no sudo or key needed)
	@status=0; \
	for t in tests/test_*.py; do \
		echo "== $$t"; \
		python3 "$$t" || { echo "FAIL $$t"; status=1; }; \
	done; \
	exit $$status
```

- The whole recipe is **one** shell command: every line but the last ends
  in `\`, so `status` survives from line to line (see "each command line
  runs in its own shell" above).
- `for t in tests/test_*.py` runs every test script, in name order.
- `python3 "$$t" || { ...; status=1; }`: if a script fails, print `FAIL`
  and remember it, but **keep going**, so one failure does not hide the
  next.
- `$$t` and `$$status` have two dollar signs because Make uses `$` for its
  own variables. `$$` passes a literal `$` through to the shell.
- `exit $$status` makes the target itself fail (non-zero) if any script
  failed. Make then prints `make: *** [Makefile:NN: test] Error 1` (the
  recipe's exit code) and `make` itself exits with 2, Make's code for
  "a target failed".

## Variables, in brief

```make
NAME := value      # set once
$(NAME)            # use it
```

Variables can be overridden from the command line: `make test NAME=other`.

`?=` sets a variable only if it is not set yet, so a value from the command
line or the environment wins:

```make
ENGINE ?= docker   # make shell ENGINE=podman  → podman
```

**Trap: built-in variables.** Make predefines some names, and `?=` does not
replace them because they are already "set". `AS` is one: it holds the
assembler, `as`. Our first draft used `AS ?= tester`, and the container
started as the user `as`. That's why the variable is called `RUN_AS`. Other
built-ins to avoid: `CC`, `CXX`, `LD`, `AR`, `RM`, `CFLAGS`. Check a name
with `make -p | grep '^NAME '`.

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

## `install` and `uninstall`

```sh
make install                    # sudo sh tools/install
make uninstall                  # sudo sh tools/uninstall
make install SUDO= ROOT=/tmp/x  # into a fake root, no sudo (tests do this)
```

- `install` copies `fido-worker`, `fido-prompt`, `fido-auth` and, last,
  `fido` into place. Each file is written as `.NAME.new` and then renamed,
  so `/etc/pam.d/fido` is never missing (a missing `fido` locks sudo; see
  docs/FLOW.md, step 3). It does **not** add `@include fido` to
  `/etc/pam.d/sudo`: do that by hand, with a root shell open.
- `uninstall` refuses, changing nothing, while any file in `/etc/pam.d`
  still includes `fido`. Remove that line first. Then it removes `fido`
  first and the other three after.
- Both copy every file they overwrite or remove to
  `/var/backups/security-fido/<time>-<pid>/` and print that path.
- `ROOT` is passed as `--root DIR`, not as an environment variable, because
  sudo resets the environment.
- Only a `ROOT` typed on the command line counts. Make turns every
  environment variable into a Make variable too, so a `ROOT` left over in
  your shell would otherwise redirect `make install`. `$(origin ROOT)` tells
  where a variable came from (`command line`, `environment`, `file`, ...):

  ```make
  FAKE_ROOT := $(if $(filter command line,$(origin ROOT)),$(ROOT))
  ```

### The `build` target

```make
BUILD_DIR ?= build

build: ## Build the Go fido-auth into build/ (needs go; nothing is installed)
	@mkdir -p "$(BUILD_DIR)"
	@sh tools/spin "Building fido-auth" env CGO_ENABLED=0 GOTOOLCHAIN=local \
		go build -trimpath -buildvcs=false \
		-ldflags='-s -w' -o "$(BUILD_DIR)/fido-auth" ./cmd/fido-auth
```

- `tools/spin MESSAGE COMMAND...` runs the command with a spinner and the
  elapsed time, then prints `Building fido-auth: done (9s)` (or `failed`,
  with the command's output). It animates only on a terminal; in a pipe, a
  log or a test it just runs the command, adding nothing. `make shell` uses
  it for the image build too. It is never used for steps that ask for
  something (apt-get, sudo, touching a key): those show their own prompts.
- `env VAR=value command` sets the variables for that one command, like
  `VAR=value command` would without `env` (here the command is `tools/spin`,
  which then runs `env`).
- `CGO_ENABLED=0`: a static binary, with no C library needed at runtime.
- `GOTOOLCHAIN=local`: use the installed Go; never download another one.
- `-trimpath -buildvcs=false`: no local paths or git details baked in.
- `-ldflags='-s -w'`: strip debug symbols, for a smaller binary.
- `make build BUILD_DIR=/tmp/x` builds somewhere else (the tests do this).
