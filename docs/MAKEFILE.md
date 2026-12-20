# How the Makefile works

A primer for this repo's `Makefile`, for someone new to Make.

## What Make does here

`make <target>` runs that target's commands; plain `make` runs `help`.
Make was built to compile programs. Here it is simply the one place that
lists every command for this repo, so nobody has to remember them.

## A rule

```make
target: prerequisites ## description
	command
	another command
```

- **Commands start with a tab, not spaces.** Spaces give `missing
  separator. Stop.`
- **Each command line runs in its own shell,** so a `cd` is forgotten by the
  next line. Lines ending in `\` join into one shell command, which is how
  the longer targets keep their variables.
- **A failing command stops the target.** Make then prints `make: ***
  [Makefile:NN: target] Error 1`, and exits with 2.
- **A leading `@`** hides the command itself and shows only its output.
- **`.PHONY: name`** says the target is a command, not a file to build.
  Every target here is phony.
- **`## description`** is this repo's own convention: `tools/help` turns
  those comments into the `make help` list. Notes in parentheses at the
  end, `(a; b)`, become one line each.

## Variables

```make
SUDO ?= sudo                 # ?= : only if not already set
args='$(if $(V),-v )...'     # $(...) is a Make variable or function
for t in tests/test_*; ...   # $$t : a literal $ for the shell
```

Override any variable on the command line: `make install SUDO=echo` prints
the sudo commands instead of running them.

Two traps, both met in this repo:

- **Built-in names.** Make predefines some variables (`AS`, `CC`, `LD`,
  `RM`, `CFLAGS`, …), and `?=` won't replace them. `AS ?= tester` once
  started the container as the user `as`, which is why the variable is
  named `RUN_AS`. Check a name with `make -p | grep '^NAME '`.
- **Environment variables become Make variables.** A `ROOT` left in your
  shell would redirect `make install`, so only a `ROOT` typed on the
  command line counts:
  `FAKE_ROOT := $(if $(filter command line,$(origin ROOT)),$(ROOT))`.

## The targets, briefly

| Target | Does |
|---|---|
| `test` | runs every `tests/test_*.py` and `test_*.sh`; one failure doesn't stop the others, and the target fails if any failed |
| `build` | `go build -C fido-auth` into `build/` (`BUILD_DIR=` elsewhere): a static binary (`CGO_ENABLED=0`), with the installed Go only (`GOTOOLCHAIN=local`) |
| `install` | stops if sudo is locked out; installs missing packages (apt asks first); builds `fido-auth` as you; then `sudo tools/install` |
| `uninstall` | `sudo tools/uninstall` (refuses while anything includes `fido`) |
| `enroll` | `pamu2fcfg` as you, then `sudo tools/enroll` |
| `doctor` | `tools/doctor`, through sudo when it can (`V=1` for every check, `SUDO=` for none) |
| `keys`, `hosts` | the plugged-in keys, or the sites with a passkey on one |
| `shell` | a throwaway Debian 13 container with your keys passed in |

`make install SUDO= ROOT=/tmp/x` installs into a fake root without sudo:
the tests do this.

## Trying things

```sh
make -n install   # dry run: print the commands, run nothing
COLUMNS=40 make   # see how help wraps
```

A new target documents itself:

```make
.PHONY: hello
hello: ## Say hello
	@echo hello
```
