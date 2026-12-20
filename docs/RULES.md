# Rules for changing this repo

A mistake here can lock the owner out of `sudo`, or let `sudo` in without
a password. These rules are not optional. The facts behind them are in
[FLOW.md](FLOW.md).

## Never on the real system

- Never run `sudo`, `ykman` or `pamu2fcfg`, and never write to `/etc`, `/usr`
  or a key.
- Run `make install`, `make uninstall` and `make enroll` (and `tools/install`,
  `tools/uninstall`, `tools/enroll`) only on a fake root (`ROOT=<tmp>`,
  `--root <tmp>`), or with `SUDO='echo ...'`, which only prints the sudo
  commands. `make -n` dry runs are fine. The same goes for any new target
  that uses sudo.
- Run `install.sh` only through `tests/test_install_script.sh`.
- Use `make doctor SUDO=` (it otherwise calls sudo).
- Inside the `make shell` container these are relaxed: it is disposable.
- Never edit `/etc/pam.d/sudo` or `common-auth` / `system-auth`, and never
  make a tool do so. `/etc/u2f_mappings` is changed only by `tools/enroll`
  (adds one credential, never removes, backs up first).

## What must stay true

- Only a successful `pam_u2f` result, through `fido-worker`, authenticates.
  Key presence, notices and helper exit codes never count.
- Every FIDO failure, timeout, Ctrl+C or missing piece falls through to
  the password. No `pam_permit`, `sufficient` or extra `success=done`.
- `fido-worker` has exactly one rule: `auth required pam_u2f.so
  authfile=...`.
- Both `pam_exec` rules in `fido` keep `seteuid`, or the helpers run as the
  user and FIDO silently never works.
- Jumps (`default=N`) in `fido` continue into the password rules: recount
  them whenever a rule changes. Too large can grant sudo with no password.
- Install creates `/etc/pam.d/fido` before anything includes it; uninstall
  refuses while anything does. A missing `fido` that is included locks
  sudo.
- The terminal is restored on every exit path.

## How code is written

- PAM helpers and tools: POSIX `sh`, absolute `/usr/bin/...` paths in what
  runs under PAM. Bash only in `_archive/`.
- Go (`fido-auth/`): standard library only. Test-only settings go through
  `-ldflags -X`, never environment variables or flags.
- Nothing installed is Python; Python is only for tests.
- Keep `tools/doctor`'s dependency list, `install.sh`'s package lists and
  `docs/TESTING.md` in step.
- Output for people ends with an empty line; machine-read modes don't.

## How work is done

- One change at a time: write the test, see it fail, then change the code.
- Commit every step as a Conventional Commit (`feat:`, `fix:`, `test:`,
  `docs:`, `build:`, `chore:`, `refactor:`, optional scope). The body says
  what changes on an installed system, or "Repo-only change".
- Report test failures as they are. Anything needing a real key goes into
  `docs/TESTING.md` for the owner.
