# Testing with a real key

The checklist for a real machine and real keys, which `make test` can't
cover. **Keep a root shell open the whole time**, so a mistake can't lock
you out. Run `sudo -k` before every `sudo -v`, so a cached login can't hide
a failure.

## Before

- [ ] `make doctor`: nothing missing; both keys in the key table, for this
      host and your user (`make enroll` adds one).
- [ ] `/etc/pam.d/sudo` includes `fido` before the password line, and
      `sudo -k; sudo -v` with the password still works.
- [ ] `make keys` lists the key. `make hosts` asks for its PIN and lists its
      stored passkeys, or explains that it has no PIN.
- [ ] You've read `pam/` and `fido-auth/main.go` as installed.

## Scenarios

- [ ] **Registered key plugged in:** `TOUCH THE KEY`, touch, then `KEY
      ACCEPTED`; no password asked.
- [ ] **Key plugged in during `KEY REQUIRED`:** `TOUCH THE KEY` after a
      moment, never a premature `WRONG KEY`. Repeat a few times.
- [ ] **Second registered key:** works on its own, plugged in before and
      during the countdown.
- [ ] **Unregistered key, or another vendor's:** `WRONG KEY`, then the
      password. A wrong password is refused.
- [ ] **User with no registered key:** "No FIDO key registered for …",
      then the password at once, with no countdown.
- [ ] **No key:** the countdown ends with no `WRONG KEY`, then the
      password.
- [ ] **Ctrl+C during the countdown, and during `TOUCH THE KEY`:** `Key
      skipped`, then the password at once.
- [ ] **No touch:** after 30 seconds, `Key skipped`, then the password; no
      `pamtester` is left running (`pgrep pamtester`).
- [ ] **Key removed while waiting for the touch:** never `KEY ACCEPTED`;
      the password.
- [ ] **After every Ctrl+C or timeout:** `stty -a` shows normal input and
      echo.
- [ ] **`sudo -i`, and sudo without a terminal:** behave as their own PAM
      files say, and the password still works.
- [ ] **Afterwards:** the root shell, and the password, still work.

## Installing and removing

```sh
make test && make doctor   # read-only first
make install               # backs up what it replaces; prints where
make doctor
```

`make install` never touches `/etc/pam.d/sudo`, `common-auth` or
`/etc/u2f_mappings`, and installs `/etc/pam.d/fido` last.

To remove it, first delete the `@include fido` line from every PAM file
that has it, check that `sudo -k; sudo -v` works with the password, then run
`make uninstall`. It refuses while any file still includes `fido`.

To roll back instead, copy the files back from the backup folder that
`make install` printed, restoring `/etc/pam.d/fido` first.

**Limits:**
- **Touch only:** no PIN (`pamtester` has no input).
- **`WRONG KEY`** means any failed check, not only an unregistered key.
