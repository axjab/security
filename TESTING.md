# Manual verification checklist (Debian 13 / sudo)

**Do not install directly on a machine without recovery access.** First inspect
`/etc/pam.d/sudo`, `/etc/pam.d/fido`, `common-auth`, and any `sudo-i` service.
Confirm `sudo` imports `fido` **before** the password fallback, and that the
fallback still works. Keep a separate, already authenticated root shell open.
Preserve the backup path printed by `make install`.

## Preconditions

- [ ] Both keys are enrolled for the **current host** and mapped to the
      correct local username in `/etc/u2f_mappings` (`make doctor` counts
      them in its key table; `make enroll` registers one more).
- [ ] Dependencies installed (`make doctor` shows none missing): `libpam-u2f`,
      `fido2-tools`, `pamtester` and `pamu2fcfg` (plus the standard core utilities). Go
      (`golang-go`) is needed only to build `fido-auth`; `make install`
      installs it if missing.
- [ ] `fido2-token -L` (read-only) lists the inserted key as `/dev/hidrawN: ...`.
      Any vendor is accepted; `pam_u2f` decides whether it is registered.
- [ ] `make keys` shows the same key. `make sites` asks for the key's PIN and
      lists the sites with a passkey on it (or says there are none); with two
      keys in, it asks for `DEV=` instead.
- [ ] Review `fido`, `fido-worker`, `fido-prompt`, and `cmd/fido-auth/main.go`.
- [ ] Test with a separate `sudo -k; sudo -v` for every scenario, so an existing
      sudo timestamp cannot conceal authentication failures.

## Scenarios

- [ ] **Correct key already inserted**: prompt `TOUCH THE KEY`; touch; green
      `KEY ACCEPTED`; sudo succeeds without Linux password.
- [ ] **Correct key inserted during `KEY REQUIRED`**: countdown yields `TOUCH
      THE KEY` after a short readiness check; touch after prompt; green
      `KEY ACCEPTED`, not a premature `WRONG KEY`. Repeat several times.
- [ ] **Second registered key**: test both preinserted and inserted during
      countdown. Both should succeed independently.
- [ ] **Unregistered key**: touch if requested; red `WRONG KEY`; Linux password
      fallback; incorrect Linux password must not grant access.
- [ ] **Other vendor's FIDO key** (if you have one, not registered): the gate
      shows `TOUCH THE KEY`; touch; red `WRONG KEY`; Linux password fallback.
- [ ] **No key**: countdown expires; no false `WRONG KEY`; Linux password
      fallback; password must succeed when correct.
- [ ] **Ctrl+C during countdown**: `Key skipped`; immediate Linux password
      fallback; no stuck raw terminal or pending FIDO process.
- [ ] **Ctrl+C while `TOUCH THE KEY` is displayed**: `Key skipped`;
      immediate Linux password fallback. Repeat after a successful key use.
- [ ] **Correct key but do not touch**: after bounded touch wait, `Key skipped`,
      password fallback; verify no orphaned `pamtester` processes.
- [ ] **Remove key during touch wait**: authentication fails or times out;
      password fallback; never show `KEY ACCEPTED`.
- [ ] **Incorrect password after FIDO rejection**: sudo must deny access.
- [ ] **Missing/nonfunctional `/usr/bin/pamtester`** (isolated test only):
      FIDO must not authorize; password fallback must still work.
- [ ] **TTY restored**: after each Ctrl+C and timeout run `stty -a`; confirm
      canonical input and echo work normally.
- [ ] **Other sudo variants**: test `sudo -i`/`sudo -v` only after inspecting
      their PAM service selection; avoid assuming they share identical rules.
- [ ] **Noninteractive or remote context**: verify failure of the FIDO gate
      does not block the existing password/recovery policy.
- [ ] **Independent root access** still works after all tests.

## Install and recovery

Run from the checked-out repository with separate root recovery session open:

```sh
# Read-only: offline tests and a check of this machine.
make test
make doctor

# Persistent changes: install the four files (uses sudo); backs up originals.
make install
make doctor        # the fido, gate and auth helper sections should be ✓
```

`make install` **does not** touch YubiKey credentials, `/etc/u2f_mappings`,
`/etc/pam.d/sudo`, or `common-auth`. It changes root-owned files in
`/usr/local/libexec` and `/etc/pam.d`, affecting new authentication attempts
immediately. There is no daemon to restart. It installs `/etc/pam.d/fido`
last, and replaces every file in one step, so `fido` is never briefly missing.

To remove it:

```sh
# 1. With the root shell open, delete the "@include fido" line from
#    /etc/pam.d/sudo (and sudo-i, and any other file that has it).
# 2. Check sudo still works with the password: sudo -k; sudo -v
make uninstall     # refuses while anything still includes fido
```

To roll back instead to the previous files, using the preserved independent
root shell, copy them back from the backup directory printed by
`make install`. Restore `/etc/pam.d/fido` **first**. Files that were new
have no backup. Do not edit `common-auth` or remove other recovery rules.

**Limitations:** This implementation is for touch-only keys; the isolated
`pamtester` worker has no interactive PIN conversation. A wrong-key notice
can reflect any FIDO verification failure, not just an unregistered key.
FIDO enumeration confirms a FIDO HID interface (any vendor), not its
authorization.
The initial, newly-inserted USB readiness race is mitigated with repeated
FIDO enumeration; real hardware is required to verify elimination.
