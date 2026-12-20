# PAM Security

Touch a FIDO2 key instead of typing your password for `sudo`. If the key is
missing, times out or fails, `sudo` asks for the password as usual. For
Debian 13 and CachyOS, through PAM and `pam_u2f`. The key is for local
terminal use only: `sudo` now, LUKS unlock and file decryption later, each
keeping a passphrase fallback.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/axjab/security/master/install.sh | sh
```

Or, from a checkout: `make install`. That's the one way to install;
`install.sh` only fetches what it needs first. Then, with a root shell
open:

1. In `/etc/pam.d/sudo`, add `@include fido` before `@include common-auth`
   (on CachyOS: `auth include fido` before `auth include system-auth`).
2. `make enroll` once per key: touch it when it blinks.
3. `make doctor`, then `sudo -k; sudo -v`.

## Use

```sh
make help       # every target
make doctor     # read-only report: keys, registrations, problems
make enroll     # register another key
make uninstall  # remove it (after taking the @include fido line out)
make test       # offline tests: no key, no sudo
make shell      # throwaway Debian 13 container, your keys passed in
```

## What's where

- `pam/`: the files `make install` copies into `/etc/pam.d` and
  `/usr/local/libexec`.
- `fido-auth/`: the Go helper that runs the key check.
- `tools/`: the scripts behind `make`.
- `tests/`: the offline tests.
- `docs/`:
  - [FLOW.md](docs/FLOW.md): how `sudo` reaches FIDO, and what breaks it.
  - [TESTING.md](docs/TESTING.md): the checklist with a real key.
  - [MAKEFILE.md](docs/MAKEFILE.md): a Make primer.
  - [RULES.md](docs/RULES.md): rules for changing the repo.

## References

- pam_u2f options: https://developers.yubico.com/pam-u2f/#moduleArguments
