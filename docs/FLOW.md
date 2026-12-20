# How `sudo` reaches FIDO

What happens, in order, when you type `sudo <command>`. Each section is one
step; `make doctor` checks the steps that can be checked without root.

## Reading `make doctor`

`make doctor` lists only what needs attention, then one summary line:

- `✗` a problem, usually with a `fix:` or `see:` line under it.
- `!` a warning: it works, but probably not how you want.
- `✓ FIDO sudo setup looks good (N checks)` when there is nothing to report.

`make doctor V=1` shows every check, grouped by the steps below. Doctor only
reads files; it never writes, never calls sudo, never touches a key.

## 1. sudo and sudoers

1. `/usr/bin/sudo` starts. It is setuid root.
2. `/etc/sudo.conf` (optional) selects the policy plugin; the default is
   sudoers.
3. `/etc/sudoers` and `/etc/sudoers.d/*` decide whether you may run the
   command and **whether you must authenticate at all**:
   - A matching `NOPASSWD` rule skips authentication. PAM, and therefore
     FIDO, never runs.
4. The timestamp in `/run/sudo/ts/<user>`: if you authenticated recently
   (default 15 minutes, `timestamp_timeout`), sudo skips authentication
   again. Use `sudo -k` before testing.
5. Only now does sudo call PAM, with the service name `sudo` (or `sudo-i`
   for `sudo -i`). See step 2.

**Checked:** not by `make doctor`. `/etc/sudoers` is readable only by root.
Check it by hand with `sudo -l`: there must be no `NOPASSWD` for your user.

**On catalyst (2026-12-20):** `(ALL : ALL) ALL`, no `NOPASSWD`, no
`timestamp_timeout`. Every `sudo` reaches PAM; FIDO always gets its turn.
`use_pty` and `!pam_silent` are set; neither affects FIDO, because the
helpers write directly to the terminal.

**Possible later check:** a root-only `sudo make doctor` mode that reads
sudoers and warns about `NOPASSWD`. Not planned yet.

## 2. `/etc/pam.d/sudo` and `/etc/pam.d/sudo-i`

PAM reads the service file named by sudo, top to bottom. Two lines matter:

```
@include fido          # try FIDO first (step 3)
@include common-auth   # then the normal password
```

- `fido` must come **before** `common-auth`. After it, the password is asked
  first and FIDO only runs if the password fails.
- `common-auth` must stay. It is the password fallback; without it a FIDO
  failure leaves no way in.
- `sudo -i` uses `/etc/pam.d/sudo-i` instead. On Debian it has its own
  `@include common-auth` and **no** `fido`, so `sudo -i` asks for the
  password only. That is safe, but surprising.

These files are edited by hand by the owner; nothing in this repo edits them.

**Checked:** `make doctor` (section "PAM wiring" with `V=1`):

| Message | Meaning |
|---|---|
| `✓ /etc/pam.d/sudo uses FIDO before the password` | Correct. |
| `✗ … does not use FIDO` | No `@include fido`: FIDO is never asked. |
| `✗ … asks for the password before FIDO` | `fido` comes after `common-auth`. |
| `✗ … has no password fallback` | No `common-auth`. |
| `! sudo -i asks for the password only` | sudo-i only: FIDO skipped, password works. |
| `✓ … (via /etc/pam.d/sudo)` | sudo-i includes `sudo`, so it behaves the same. |

Doctor understands `@include NAME` and `auth include|substack NAME`, and
ignores commented-out lines.

## 3. `/etc/pam.d/fido`

The file `sudo` pulls in with `@include fido`. It holds two rules:

```
auth [success=ignore default=1] pam_exec.so quiet quiet_log /usr/local/libexec/fido-prompt 9
auth [success=done   default=ignore] pam_exec.so quiet quiet_log /usr/local/libexec/fido-auth
```

1. **Gate** (`fido-prompt`, step 4). Success: go on to rule 2. Anything
   else: `default=1` skips one rule, i.e. rule 2, leaving the file.
2. **Auth** (`fido-auth`, step 5). Success: `done`, sudo is authenticated.
   Anything else: `ignore`, leave the file and continue to `common-auth`.

Either way, a failure ends up at the password prompt.

### What PAM does when this file is wrong

Verified against the real libpam on Debian 13 (2026-12-20), with `sudo`
doing `@include fido` then the password:

| `/etc/pam.d/fido` | Result |
|---|---|
| Missing | Correct password refused (`System error`): **sudo locked** |
| Only comments, no rules | FIDO off, password works |
| As above (`default=1`) | Correct password accepted, wrong one refused |
| A jump past its last rule | **Unpredictable, possibly no password at all** (below) |

**Jumps do not stop at the end of this file.** PAM flattens `@include` into
one list, so `default=N` in `fido` can jump into the lines that follow it in
`/etc/pam.d/sudo`, i.e. into `common-auth`. Debian's `common-auth` is:

```
auth [success=1 default=ignore] pam_unix.so   # the password
auth requisite                  pam_deny.so   # wrong password: stop, refuse
auth required                   pam_permit.so
```

Verified with that shape (2026-12-20), gate failing (no key):

| Gate rule | What it skips | Result |
|---|---|---|
| `default=1` (correct) | `fido-auth` | Password asked |
| `default=2` | `fido-auth`, the password | Refused without asking: **sudo locked** |
| `default=3` | `fido-auth`, the password, `pam_deny` | **sudo granted with no password** |

So:

- **Never remove `/etc/pam.d/fido` while `sudo` still includes it.** On
  uninstall, remove the `@include fido` line first. On install, create the
  file first.
- **Recount the jumps** whenever a rule is added or removed. A wrong count
  is not just a lock-out risk: it can **skip the password check entirely**.

(Correction: the first version of this section said an over-long jump only
locks you out. That probe had nothing after the password line. Found by
a real-libpam test of the repo's `fido` file.)

**Checked:** `make doctor` (section "/etc/pam.d/fido" with `V=1`):

| Check | Problem message |
|---|---|
| Exists | `✗ … is not installed`, or `✗ … is missing, but sudo includes it: sudo is BROKEN` |
| Rules | `✗ /etc/pam.d/fido: rule N …`: a non-`auth` rule, `sufficient` or `pam_permit` (success without a key), or a jump past the last rule (`DANGEROUS`) |
| Same as the repo | `✗ … differs from the repo`, with the `diff` command to see how. If only whole-line comments or blank lines differ: `! … in comments only` (a warning). |

## 4. The gate: `/usr/local/libexec/fido-prompt`

Rule 1 of `/etc/pam.d/fido` runs the gate as **root**, with a timeout in
seconds (`fido-prompt 9`). It decides whether trying FIDO makes sense:

- A FIDO key is present and ready: exit 0, go on to rule 2 (`fido-auth`).
- No key: show `KEY REQUIRED [9s]` and poll 4 times a second. The key
  must look ready on 3 polls in a row (a freshly plugged key needs a moment).
- Timeout: exit 1. Ctrl+C: `Key skipped`, exit 130. Either way rule 2 is
  skipped and the password is asked.
- The timeout must be 1-30; anything else makes the gate exit 1 at once.

The gate never authenticates anything. It only decides whether to try.

### What PAM does when the gate is wrong

Verified against real libpam (2026-12-20): a **missing or non-executable**
gate is skipped like a failure. FIDO is not tried, the correct password
works, a wrong password is refused. Safe.

The real risk is **who can write it**. It runs as root on every `sudo`, so
anyone who can modify the file, or its directory, can run code as root.

**Checked:** `make doctor` (section "Gate" with `V=1`):

| Check | Problem message |
|---|---|
| Installed and executable | `✗ The gate (…) is not installed: FIDO is skipped, the password still works` |
| Root-only | `✗ /usr/local/libexec … is not owned by root` or `… is writable by non-root` (the gate and its directory) |
| Same as the repo | `✗ The gate differs from the repo`, with the `diff` command; `!` if only whole-line comments or blank lines differ (the `#!` line always counts) |
| Timeout 1-30 | `✗ Gate timeout … in /etc/pam.d/fido …: FIDO is always skipped` |

**Any FIDO key** passes the gate, from any vendor: it asks `fido2-token -L`
for a `/dev/hidrawN:` device. Until 2026-12-20 it only accepted Yubico
(USB vendor `1050`, checked with `lsusb`). Passing the gate proves nothing:
`pam_u2f` (step 5) decides whether the key is a registered one.
