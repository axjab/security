# PAM Security

> FIDO2/YubiKey touch authentication for `sudo` on Debian 13, through PAM
> (`pam_u2f`), with the password as fallback. Touch the key instead of typing
> the password; if the key is missing, times out or fails, `sudo` asks for the
> password as usual.

From here shall originate the package `core-sec` intended for my core package
suites.

The key is for local terminal use only: `sudo` now, LUKS disk unlock and file
decryption later, each keeping a passphrase fallback.

## Usage

```sh
make help       # list every target
make doctor     # read-only health check of this machine
make install    # install missing packages, build fido-auth, install PAM files
make enroll     # register a key for you in /etc/u2f_mappings (touch it)
make uninstall  # remove the PAM files
make test       # offline tests, no key or sudo needed
make shell      # throwaway Debian 13 container with your keys passed in
```

`make install` never edits `/etc/pam.d/sudo`: add `@include fido` there
yourself, before `@include common-auth`. See `docs/FLOW.md`.

## Content

- `fido` → `/etc/pam.d/fido`: included by `sudo` before `common-auth`; runs
  the gate and `fido-auth`, then falls through to the password.
- `fido-worker` → `/etc/pam.d/fido-worker`: isolated `pam_u2f` service, the
  only rule that can authenticate.
- `fido-prompt` → `/usr/local/libexec/`: insertion gate and notices (POSIX sh).
- `cmd/fido-auth/` → `/usr/local/libexec/fido-auth`: the touch prompt (Go,
  standard library only).
- `/etc/u2f_mappings`: registered keys, written by `make enroll`.
- `tools/`: installer, uninstaller, enrolment, doctor, test container.
- `docs/`: `FLOW.md` (how `sudo` reaches FIDO), `MAKEFILE.md`.
- `TESTING.md`: manual checklist with a real key.

Dependencies:
- libpam-u2f, libpam-modules (`pam_exec`)
- pamtester
- fido2-tools
- pamu2fcfg
- coreutils (`stty`, `dd`, `timeout`, `sleep`), grep
- golang-go (build only)

Recommended:
- ykman

## References

- https://developers.yubico.com/pam-u2f/#moduleArguments
