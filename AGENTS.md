# AGENTS.md

Instructions for coding agents. `README.md` is for humans and maintained by the
owner: do not edit it unless explicitly asked.

## What this is

Draft Debian package `core-sec`: FIDO2/YubiKey touch authentication for `sudo`
via PAM, with password fallback, plus `yubikey-touch/`, a separate user-level
touch-notification service. Target: Debian 13.

## Safety rules (non-negotiable)

Mistakes here can lock the owner out of `sudo`.

- Never run `make install`, `make uninstall` or `make enroll` (or
  `tools/install`, `tools/uninstall`, `tools/enroll`) except on a fake root: `make install SUDO= ROOT=<temp
  dir>`, or `--root <temp dir>`; or with `SUDO='echo ...'`, which only prints
  the sudo commands (`make install` calls `sudo apt-get` and `sudo
  tools/install`). Dry runs with `make -n` are fine. Same for any future
  target that uses sudo.
  Inside the `make shell` container these rules are relaxed: it is
  disposable, so sudo targets may be run there. Never on the host.
- Never run `install.sh` for real: only through `tests/test_install_script.sh`,
  with its fake PATH and `SUDO='echo ...'`.
- Never run `yubikey-touch/install.sh`, `sudo`, `ykman`,
  `pamu2fcfg`, or anything that writes to `/etc`, `/usr`, or a key. Tests must
  be offline and use mocks or temporary PAM config dirs.
- Never edit `/etc/pam.d/sudo` or `common-auth`, and do not make the
  installer do so. `/etc/u2f_mappings` is changed only by `tools/enroll`
  (behind `make enroll`, run by the owner with a key): it adds one
  credential, never removes, and backs up first. Agents run it only on a
  fake root, with a fake `pamu2fcfg` (`PAMU2FCFG=`).
- Preserve these invariants:
  - Only a successful `pam_u2f` result (via `fido-worker`) may authenticate.
    Key presence, notice output, or helper exit codes never count.
  - Every FIDO failure, timeout, Ctrl+C, or missing dependency falls through to
    the existing password stack. Never add `pam_permit`, `sufficient`, or
    `success=done` paths that bypass it.
  - `fido-worker` contains exactly one `auth` rule and no fallback.
  - Both `pam_exec` rules in `fido` keep `seteuid`: without it the helpers
    run as the calling user (sudo's real uid), `fido-auth` refuses, and FIDO
    silently never works.
  - The terminal is always restored (raw mode, echo) on every exit path.
- PAM jump counts (`default=N`) in `fido` must be rechecked whenever rules are
  added, removed, or reordered.
- Verified on Debian 13: if `sudo` includes `fido` and `/etc/pam.d/fido` is
  missing, sudo refuses even the correct password. Install: create `fido`
  before adding `@include fido`. Uninstall: remove `@include fido` before
  removing `fido`.
- Jumps in `fido` cross the `@include` boundary into `common-auth`. A
  `default=N` that is too large can lock sudo, or **grant it with no
  password at all** (verified: `default=3` with Debian's common-auth).
  See docs/FLOW.md, step 3.

## Files

| Path | Installed to | Notes |
|---|---|---|
| `fido` | `/etc/pam.d/fido` | Included by sudo before `common-auth`. |
| `fido-worker` | `/etc/pam.d/fido-worker` | Isolated `pam_u2f` service, run by `pamtester`. |
| `fido-prompt` | `/usr/local/libexec/` | POSIX sh: insertion gate and display-only notices. |
| `cmd/fido-auth/`, `go.mod` | `/usr/local/libexec/fido-auth` (via `make build` → `build/`) | The Go `fido-auth`. `make install` builds and installs it; `tools/install --auth` refuses anything that is not a compiled program. |
| `TESTING.md` | – | Manual hardware checklist; update when behaviour changes. |
| `Makefile` | – | Main interface: install, uninstall, test, everything. |
| `tools/container/` | – | Disposable Debian 13 image behind `make shell`. User `tester`, password sudo (never `NOPASSWD`: it would skip PAM). The host's FIDO keys are always passed in; `entrypoint` (as root) gives `RUN_AS` access to them, then becomes `RUN_AS`. |
| `tools/install`, `tools/uninstall` | – | Behind `make install` / `make uninstall`. `--root DIR` for a fake root. Install puts `fido` last; uninstall refuses while anything includes `fido`, then removes it first. Both back up to `/var/backups/security-fido/`. |
| `tools/help` | – | Formats `make help` from the `## ` comments: fits the terminal (max 80 columns), colour only on a TTY. |
| `tools/enroll` | – | Behind `make enroll`: adds one `pamu2fcfg` credential for a user to `/etc/u2f_mappings`. Strict input, refuses duplicates, backs up, atomic replace. `--root DIR` for tests. |
| `tools/spin` | – | Spinner and elapsed time for slow, silent steps (`go build`, the `make shell` image build) on a terminal; elsewhere it just runs the command. Never for anything that needs input (apt-get, sudo, a key touch). |
| `tools/doctor` | – | Read-only health check behind `make doctor` (which runs it through sudo when it can, to read root-only files). `DOCTOR_ROOT` fakes `/` for tests. |
| `yubikey-touch/` | `usr/` tree | Disabled by the owner; kept for possible future use. Do not delete, extend, or wire into `make`. |
| `install.sh` | – | One-command installer for Debian 13 and CachyOS (`curl … \| sh`, or `sh install.sh` in a checkout): installs what `make install` needs, clones to `DEST` if needed, runs `make install`, prints the manual steps. Never edits PAM files or registers keys. |

## Interface

`make` is the single entry point for humans and agents. Every repeatable
action (install, uninstall, test, check) gets a `make` target with a `##`
description; do not add standalone scripts or instructions that bypass it.
The one exception is `install.sh`, which exists so a machine without the
repo can get it; it ends in `make install` and adds nothing else. `make
install` is the only canonical way to install; there is no packaging.
Run `make help` to see what exists. See `docs/MAKEFILE.md`.

## Conventions

- PAM helpers: POSIX `sh` (no bashisms), absolute `/usr/bin/...` paths, and
  `check_dependencies` updated with any new binary. Bash is used only in
  `yubikey-touch/`.
- Nothing installed is Python. Python is used only by tests; do not add it
  anywhere else.
- Go: standard library only (no `require` in `go.mod`, no `go.sum`); build
  with `make build` (`CGO_ENABLED=0`, `GOTOOLCHAIN=local`). Test-only
  settings go through `-ldflags -X`, never environment variables or flags.
- Keep `tools/doctor`'s dependency list, `install.sh`'s package lists, and `TESTING.md`
  preconditions consistent with each other.
- Work incrementally: one change at a time, test first, then change.
- Commit every significant step. Use Conventional Commits
  (`feat:`, `fix:`, `test:`, `docs:`, `build:`, `chore:`, `refactor:`; optional
  scope such as `fix(fido-prompt):`). The body states what changes on an
  installed system, or "Repo-only change".

## Verification

```sh
make test     # all offline tests (read-only)
make doctor SUDO=   # read-only check of this machine; SUDO= because make
                    # doctor otherwise calls sudo, which agents never do
sh -n fido-prompt tools/doctor tools/install tools/uninstall
python3 tests/test_gate.py        # mocked FIDO detection, real PTY
python3 tests/test_fido_auth.py   # Go fido-auth on a real PTY, mocks (no root)
```

Tests are plain scripts (no pytest). Report failures as-is; do not weaken an
assertion to make a test pass. Anything involving a real key belongs in
`TESTING.md` for the owner to run.
