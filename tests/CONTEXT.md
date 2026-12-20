# tests/: the offline tests

`make test` runs every `test_*.py` and `test_*.sh`, as a normal user, with
no sudo and no key. Each test is a plain script (no pytest) that prints
`PASS` and `FAIL` lines and exits non-zero on any failure.

How they stay offline:

- **Fake roots:** a temp folder in place of `/` (`--root`, `ROOT=`,
  `DOCTOR_ROOT=`).
- **`SUDO='echo …'`:** prints each sudo command instead of running it.
- **Fakes:** mocks for `pamtester`, `fido2-token`, `pamu2fcfg`, `git`,
  `pacman` and the container engine, often on a private `PATH`.
- **Real libpam** with a temp config folder (`test_pam_fido.py`), and real
  pseudo-terminals for the gate and `fido-auth`.

Test first: write the check, see it fail, then change the code. Never
weaken an assertion to make it pass. A check for a security property (a
refusal, a cleanup, a lock-out guard) should be shown to fail on a
deliberately broken copy. Anything that needs a real key belongs in
[docs/TESTING.md](../docs/TESTING.md).
