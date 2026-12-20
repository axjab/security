# tools/: the scripts behind make

Each runs through a `make` target; run them directly only in tests.

| Script | Behind | Job |
|---|---|---|
| `install` | `make install` | copies `pam/` and the built `fido-auth` into place, with `/etc/pam.d/fido` last. Replaces each file in one step, backs up to `/var/backups/security-fido/`. `--auth FILE` takes only a compiled program. |
| `uninstall` | `make uninstall` | refuses while any PAM file includes `fido`; then removes `fido` first, with backups |
| `enroll` | `make enroll` | adds one `pamu2fcfg` credential to `/etc/u2f_mappings`: strict input, no duplicates, backup, replaced in one step |
| `doctor` | `make doctor` | read-only report: connected keys, registered keys, then problems. `--missing-packages` and `--check-lockout` are read by `make install`. |
| `hosts` | `make keys`, `make hosts` | lists the plugged-in keys, or the sites with a passkey stored on one (needs the key's PIN) |
| `help` | `make help` | formats the `## ` comments of the `Makefile` to fit the terminal |
| `spin` | `make build`, `make shell` | spinner and elapsed time for slow, silent steps; on a non-terminal, it just runs the command |
| `container/` | `make shell` | throwaway Debian 13 image. User `tester` with password sudo (never `NOPASSWD`), the host's keys passed in. |

**For tests:** `install`, `uninstall` and `enroll` take `--root DIR`.
`doctor` reads `DOCTOR_ROOT` (a fake `/`), `DOCTOR_OWNER_UID`,
`DOCTOR_FIDO2_TOKEN` and `DOCTOR_FIDO_AUTH`.

**Checked by:** one `tests/test_<name>.sh` per tool.
