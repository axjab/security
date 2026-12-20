# AGENTS.md

Instructions for coding agents. `README.md` is for humans and maintained by the
owner: do not edit it unless explicitly asked.

## What this is

Draft Debian package `core-sec`: FIDO2/YubiKey touch authentication for `sudo`
via PAM, with password fallback, plus `yubikey-touch/`, a separate user-level
touch-notification service. Target: Debian 13.

## Safety rules (non-negotiable)

Mistakes here can lock the owner out of `sudo`.

- Never run `make install` or `make uninstall` (or `tools/install`,
  `tools/uninstall`) except on a fake root: `make install SUDO= ROOT=<temp
  dir>`, or `--root <temp dir>`; or with `SUDO='echo ...'`, which only prints
  the sudo commands (`make install` calls `sudo apt-get` and `sudo
  tools/install`). Dry runs with `make -n` are fine. Same for any future
  target that uses sudo.
  Inside the `make shell` container these rules are relaxed: it is
  disposable, so sudo targets may be run there. Never on the host.
- Never run `yubikey-touch/install.sh`, `sudo`, `ykman`,
  `pamu2fcfg`, or anything that writes to `/etc`, `/usr`, or a key. Tests must
  be offline and use mocks or temporary PAM config dirs.
- Never edit `/etc/pam.d/sudo`, `common-auth`, or `/etc/u2f_mappings`, and do
  not make the installer do so.
- Preserve these invariants:
  - Only a successful `pam_u2f` result (via `fido-worker`) may authenticate.
    Key presence, notice output, or helper exit codes never count.
  - Every FIDO failure, timeout, Ctrl+C, or missing dependency falls through to
    the existing password stack. Never add `pam_permit`, `sufficient`, or
    `success=done` paths that bypass it.
  - `fido-worker` contains exactly one `auth` rule and no fallback.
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
| `fido-auth` | – | The old Python version; no longer installed. Kept only until it is removed. |
| `cmd/fido-auth/`, `go.mod` | `/usr/local/libexec/fido-auth` (via `make build` → `build/`) | The Go `fido-auth`. `make install` builds and installs it; `tools/install --auth` refuses anything that is not a compiled program. |
| `TESTING.md` | – | Manual hardware checklist; update when behaviour changes. |
| `Makefile` | – | Main interface: install, uninstall, test, everything. |
| `tools/container/` | – | Disposable Debian 13 image behind `make shell`. User `tester`, password sudo (never `NOPASSWD`: it would skip PAM). |
| `tools/install`, `tools/uninstall` | – | Behind `make install` / `make uninstall`. `--root DIR` for a fake root. Install puts `fido` last; uninstall refuses while anything includes `fido`, then removes it first. Both back up to `/var/backups/security-fido/`. |
| `tools/doctor` | – | Read-only health check behind `make doctor`. `DOCTOR_ROOT` fakes `/` for tests. |
| `yubikey-touch/` | `usr/` tree | Disabled by the owner; kept for possible future use. Do not delete, extend, or wire into `make`. |
| `.pkg/packages/core-sec/` | – | Draft Debian package metadata. Deferred: leave until the end. |

## Interface

`make` is the single entry point for humans and agents. Every repeatable
action (install, uninstall, test, check) gets a `make` target with a `##`
description; do not add standalone scripts or instructions that bypass it.
Run `make help` to see what exists. See `docs/MAKEFILE.md`.

## Conventions

- PAM helpers: POSIX `sh` (no bashisms), absolute `/usr/bin/...` paths, and
  `check_dependencies` updated with any new binary. Bash is used only in
  `yubikey-touch/`.
- `fido-auth` is Python today and is being moved to Go (`cmd/fido-auth`). Do
  not add Python anywhere new. Python stays only for tests.
- Go: standard library only (no `require` in `go.mod`, no `go.sum`); build
  with `make build` (`CGO_ENABLED=0`, `GOTOOLCHAIN=local`). Test-only
  settings go through `-ldflags -X`, never environment variables or flags.
- Keep `tools/doctor`'s dependency list, `DEBIAN/control`, and `TESTING.md`
  preconditions consistent with each other.
- Work incrementally: one change at a time, test first, then change.
- Commit every significant step. Use Conventional Commits
  (`feat:`, `fix:`, `test:`, `docs:`, `build:`, `chore:`, `refactor:`; optional
  scope such as `fix(fido-prompt):`). The body states what changes on an
  installed system, or "Repo-only change".

## Verification

```sh
make test     # all offline tests (read-only)
make doctor   # read-only check of the machine it runs on
sh -n fido-prompt tools/doctor tools/install tools/uninstall
python3 -c 'import ast;ast.parse(open("fido-auth").read())'
python3 tests/test_gate.py        # mocked FIDO detection, real PTY
python3 tests/test_fido_auth.py   # Python and Go fido-auth, same scenarios (no root)
```

Tests are plain scripts (no pytest). Report failures as-is; do not weaken an
assertion to make a test pass. Anything involving a real key belongs in
`TESTING.md` for the owner to run.
