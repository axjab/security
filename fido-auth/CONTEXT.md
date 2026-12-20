# fido-auth/: the Go helper

`main.go` is the program `/etc/pam.d/fido` runs after the gate. It never
checks the key itself: it runs `pamtester fido-worker <user> authenticate`
in its own session, shows `TOUCH THE KEY`, and waits up to 30 seconds. It
exits 0 only if `pamtester` did; on Ctrl+C or the timeout it kills
`pamtester`. The terminal is restored on every path. In full:
[docs/FLOW.md](../docs/FLOW.md), step 5.

- **Standard library only:** `go.mod` has no `require`, and there is no
  `go.sum`.
- **Build:** `make build`, which writes `build/fido-auth` (a static binary).
  `make install` builds it, then installs it as
  `/usr/local/libexec/fido-auth`.
- **Test settings:** the `pamtester` and notice paths, the root check and
  the timeout can only be changed at link time (`-ldflags -X main.…`).
  There are no environment variables or flags: it runs as root on every
  sudo.

**Checked by:** `tests/test_build.sh` (build, static, `go vet`, refusals)
and `tests/test_fido_auth.py` (success, failure, Ctrl+C and timeout on a
real terminal, with mocks).
