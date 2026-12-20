# AGENTS.md

Instructions for coding agents. `README.md` is for humans and maintained by the
owner: do not edit it unless explicitly asked.

## What this is

Draft Debian package `core-sec`: FIDO2/YubiKey touch authentication for `sudo`
via PAM, with password fallback, plus `yubikey-touch/`, a separate user-level
touch-notification service. Target: Debian 13.

## Safety rules (non-negotiable)

Mistakes here can lock the owner out of `sudo`.

- Never run `install.sh --apply`, `yubikey-touch/install.sh`, `sudo`, `ykman`,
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

## Files

| Path | Installed to | Notes |
|---|---|---|
| `fido` | `/etc/pam.d/fido` | Included by sudo before `common-auth`. |
| `fido-worker` | `/etc/pam.d/fido-worker` | Isolated `pam_u2f` service, run by `pamtester`. |
| `fido-prompt` | `/usr/local/libexec/` | POSIX sh: insertion gate and display-only notices. |
| `fido-auth` | `/usr/local/libexec/` | Python: cancellable touch auth via `pamtester`. |
| `install.sh` | – | Root installer with backups. |
| `TESTING.md` | – | Manual hardware checklist; update when behaviour changes. |
| `yubikey-touch/` | `usr/` tree | Independent component; see its README. |
| `.pkg/packages/core-sec/` | – | Draft Debian package metadata. |

## Conventions

- PAM helpers: POSIX `sh` (no bashisms), absolute `/usr/bin/...` paths, and
  `check_dependencies` updated with any new binary. Bash is used only in
  `yubikey-touch/`.
- `fido-auth`: Python 3 standard library only.
- Keep `install.sh`'s dependency list, `DEBIAN/control`, and `TESTING.md`
  preconditions consistent with each other.
- Small, reviewable commits; messages state what changes on an installed system.

## Verification

```sh
sh -n fido-prompt install.sh
python3 -c 'import ast;ast.parse(open("fido-auth").read())'
python3 tests/test_gate.py        # mocked USB/FIDO, real PTY
python3 tests/test_fido_auth.py   # needs root; libpam at x86_64 Debian path
```

Tests are plain scripts (no pytest). Report failures as-is; do not weaken an
assertion to make a test pass. Anything involving a real key belongs in
`TESTING.md` for the owner to run.
