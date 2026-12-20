# AGENTS.md

Touch a FIDO2 key instead of typing your password for `sudo` (PAM,
`pam_u2f`); the password stays as the fallback. Debian 13 and CachyOS.
Installed only with `make install` (`install.sh` just ends in it). There
is no packaging.

**Read [docs/RULES.md](docs/RULES.md) before changing anything:** a
mistake here locks the owner out of `sudo`. `README.md` is the owner's:
edit it only when asked.

## Where things live

| Path | What |
|---|---|
| `Makefile` | the interface; `make help` lists every target |
| [`pam/`](pam/CONTEXT.md) | what `make install` copies: the PAM files and the gate |
| [`fido-auth/`](fido-auth/CONTEXT.md) | the Go helper that runs and supervises the key check |
| [`tools/`](tools/CONTEXT.md) | scripts behind the `make` targets; the test container |
| [`tests/`](tests/CONTEXT.md) | offline tests behind `make test` |
| `install.sh` | one-command installer: prerequisites, clone, `make install` |
| `docs/` | [FLOW](docs/FLOW.md) (how `sudo` reaches FIDO), [RULES](docs/RULES.md), [TESTING](docs/TESTING.md) (with a real key), [MAKEFILE](docs/MAKEFILE.md) (a Make primer) |
| `_archive/` | `yubikey-touch`, disabled; kept, not wired into `make` |

## Route by task

| To | Read | Done when |
|---|---|---|
| change a PAM file or the gate | RULES, FLOW, `pam/CONTEXT.md` | `make test` passes |
| change `fido-auth` | `fido-auth/CONTEXT.md` | `make test` passes |
| change a `make` target or a tool | `tools/CONTEXT.md`, MAKEFILE | `make test` passes |
| add or fix a test | `tests/CONTEXT.md` | `make test` passes |
| check a real key | TESTING | the owner runs it |
| look at this machine | `make doctor SUDO=` (read-only, no sudo) | – |

## The one rule

Nothing is done until `make test` passes, and a test is never weakened to
make it pass.
