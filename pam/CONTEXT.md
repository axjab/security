# pam/: what make install copies

| File | Installed as | Job |
|---|---|---|
| `fido` | `/etc/pam.d/fido` | included by `sudo` before the password: runs the gate, then `fido-auth` |
| `fido-worker` | `/etc/pam.d/fido-worker` | the one rule that checks the key: `pam_u2f`, run by `fido-auth` through `pamtester` |
| `fido-prompt` | `/usr/local/libexec/fido-prompt` | the gate (is a registered key worth trying?) and the on-screen notices |

`fido-auth`, installed next to `fido-prompt`, is built from
[`../fido-auth/`](../fido-auth/CONTEXT.md).

How they work together, and what PAM does when one is wrong:
[docs/FLOW.md](../docs/FLOW.md), steps 3 to 6. The rules they must keep:
[docs/RULES.md](../docs/RULES.md).

**Checked by:** `tests/test_pam_fido.py` (the real `fido` through the real
libpam), `tests/test_gate.py`, and `make doctor` on an installed system.
