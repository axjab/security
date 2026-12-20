# How `sudo` reaches FIDO

What happens, in order, when you type `sudo <command>`. Each section is one
step; `make doctor` checks the steps that can be checked without root.

## Reading `make doctor`

`make doctor` always shows two blocks of information first: the **connected
keys**, numbered, with name, USB ID, USB **serial number** (if the key
exposes one; YubiKeys hide it by default) and USB **port**, so similar keys
can be told apart, plus what `fido2-token -I` reports: FIDO versions,
firmware, PIN, transports (no touch needed); and the **registered
users and keys** (or "none yet"). Then it lists what needs attention, then
one summary line:

- `✗` a problem, usually with a `fix:` or `see:` line under it.
- `!` a warning: it works, but probably not how you want.
- `✓ FIDO sudo setup looks good (N checks)` when there is nothing to report.

`make doctor V=1` shows every check, grouped by the steps below. Doctor only
reads files; it never writes and never touches a key.

`make doctor` runs it through `sudo` by itself, so root-only files such as
the key list can be read; that asks for your key or password like any sudo.
sudo is optional: if it is locked out, declined or fails, doctor runs
without it and says so, and root-only files are skipped with a `·` note
(not a problem, not a warning). No sudo when you are already root, or with
`make doctor SUDO=`.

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

On Arch (CachyOS) the same two lines read `auth include fido` and
`auth include system-auth`; doctor accepts both forms and its hints use the
one your file uses.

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
| `· sudo -i asks for the password only` (`V=1` only) | sudo-i only: FIDO skipped, password works. A choice, not flagged. |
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

Both rules say **`seteuid`**. Without it, `pam_exec` runs its program with
the caller's *real* user id, which under sudo is **you**, not root. Then
`fido-auth` refuses to run (it must be root), silently, and sudo goes
straight to the password: no `TOUCH THE KEY`, no error. Found in the test
container (2026-12-20); FIDO via sudo had likely never worked before. It
also matters for safety: a `fido-auth` running as you could be tampered with
by any program running as you. `make doctor` flags a missing `seteuid`.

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

- **Never remove `/etc/pam.d/fido` while anything still includes it.** On
  uninstall, remove the `@include fido` line first. On install, create the
  file first. `make install` and `make uninstall` follow this order, and
  `make uninstall` refuses while any file in `/etc/pam.d` includes `fido`.
  Any rule type counts: verified, a missing `fido` behind
  `account include fido` fails sudo's account check, so sudo is refused too.
  If it happens anyway, sudo says `unable to initialize PAM: Critical error -
  immediate abort` (seen in the test container, 2026-12-20). `make install`
  can't fix it, because it needs sudo: it checks for this first, stops before
  any sudo command, and explains the recovery from a root shell
  (`make install SUDO=` as root, or remove the `@include fido` line).
- **Recount the jumps** whenever a rule is added or removed. A wrong count
  is not just a lock-out risk: it can **skip the password check entirely**.

(Correction: the first version of this section said an over-long jump only
locks you out. That probe had nothing after the password line. Found by
a real-libpam test of the repo's `fido` file.)

**Checked:** `make doctor` (section "/etc/pam.d/fido" with `V=1`):

| Check | Problem message |
|---|---|
| Exists | `✗ … is not installed`, or `✗ … is missing, but /etc/pam.d/X includes it: sudo is BROKEN` (any service, any rule type) |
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

- Nothing registered for this user in the registered-keys file (step 7):
  skip FIDO at once, with no countdown. With a key plugged in it says so:
  `No FIDO key registered for <user>: using the password (make enroll)`.
  (Before, pam_u2f was tried anyway and could only refuse: a misleading
  `WRONG KEY`.)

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

## 5. The auth helper: `/usr/local/libexec/fido-auth` and `/etc/pam.d/fido-worker`

Rule 2 of `/etc/pam.d/fido` runs `fido-auth` as **root**. It is the only
step that can say "authenticated", and it never checks the key itself: it
runs the real check in a separate process and supervises it.

What it does, in order:

1. **Refuses odd input.** Exits 1 unless it runs as root, `PAM_USER` is set,
   and `PAM_TTY` is `/dev/pts/N` or `/dev/ttyN`.
2. **Takes over the terminal.** Opens `PAM_TTY` and switches it to raw mode,
   so it can see Ctrl+C as a byte (sudo may ignore the Ctrl+C signal).
3. **Starts the check.** Runs
   `pamtester -I tty=<tty> fido-worker <user> authenticate` in its own
   process group. `pamtester` runs a complete PAM login against the service
   `/etc/pam.d/fido-worker`, which holds exactly one rule:
   `auth required pam_u2f.so authfile=/etc/u2f_mappings`.
   `pam_u2f` makes the key blink and verifies the touch against the
   registered credentials.
4. **Shows `TOUCH THE KEY`** (via `fido-prompt touch`), only now that it can
   catch Ctrl+C.
5. **Waits**, up to 30 seconds, for whichever comes first:
   - `pamtester` exits 0: `KEY ACCEPTED`, `fido-auth` exits 0, and sudo is
     authenticated (`success=done`).
   - `pamtester` exits non-zero: `WRONG KEY`, exit 1, on to the password.
   - Ctrl+C or the 30 seconds run out: kill `pamtester`'s process group,
     `Key skipped`, exit 1, on to the password.
6. **Restores the terminal** on every path, including errors.

Why the detour through `pamtester` instead of calling `pam_u2f` directly
in `/etc/pam.d/fido`? Inside sudo's own PAM stack, `pam_u2f` blocks while it
waits for a touch and cannot be interrupted. As a separate process it can
be killed on Ctrl+C or a timeout.

`fido-auth` is a Go program (`cmd/fido-auth`, standard library only).
`make install` builds it (`make build`, as you, not root) and installs
`build/fido-auth`. It replaced an earlier Python script with the same
behaviour; `tests/test_fido_auth.py` showed the two behave the same.

### What PAM does when this step is wrong

Verified against real libpam (2026-12-20):

| Situation | Result |
|---|---|
| `fido-auth` missing or not executable | Skipped: FIDO not tried, correct password works, wrong one refused. Safe. |
| `/etc/pam.d/fido-worker` missing | PAM silently uses **`/etc/pam.d/other`** for `pamtester` instead. |

The second is a trap. Debian's `other` is `common-auth` (the password),
which `pamtester` cannot answer here (no input), so it fails and you get the
password prompt: safe by luck. If `other` were permissive (`pam_permit`),
**any plugged-in key would grant sudo**.

`fido-worker` must stay exactly one rule:

- **No second rule and no `@include`.** Anything else that can succeed
  bypasses the key.
- **`required`** (or `requisite`), never `sufficient`/`optional`.
- **`authfile=`** pointing at a root-owned file. Without it `pam_u2f` reads
  `~/.config/Yubico/u2f_keys`, which the user, or any program running as
  them, can change to add a key of their own.

**Checked:** `make doctor` (section "Auth helper" with `V=1`):

| Check | Problem message |
|---|---|
| `fido-auth` installed | `✗ The auth helper (…) is not installed: FIDO is skipped, the password still works` |
| `fido-auth` root-only | `✗ /usr/local/libexec/fido-auth is writable by non-root` (or not owned by root) |
| `fido-auth` is the current build | `✗ The auth helper differs from the built fido-auth`, or `✗ … is still the old Python script` (fix: `make install`); `!` if nothing is built to compare with |
| `fido-worker` installed | `✗ /etc/pam.d/fido-worker is not installed: pamtester falls back to /etc/pam.d/other` |
| `fido-worker` rule | `✗ /etc/pam.d/fido-worker: …`: not exactly one rule, not `auth`, not `pam_u2f.so`, not `required`, or no `authfile=` |
| `fido-worker` same as the repo | `✗ /etc/pam.d/fido-worker differs from the repo` |

`pamtester` itself is checked under Dependencies.

## 6. `pam_u2f`: the actual key check

`pamtester` runs `/etc/pam.d/fido-worker`, whose one rule loads `pam_u2f`.
It:

1. Reads the credentials registered for `PAM_USER` from the `authfile=`
   file (`/etc/u2f_mappings`, step 7).
2. Asks the plugged-in key to sign a challenge for this host's origin
   (`pam://<hostname>` by default), which makes the key blink.
3. Waits for the touch, then checks the signature against a registered
   credential. Only then does it return success.

So the key must have been registered **for this host and this user**. If
the hostname changes, the registration no longer matches and FIDO falls back
to the password (safe).

`fido-auth` gives `pam_u2f` no way to ask questions (`pamtester` runs with no
input). That makes this a **touch-only** setup: no PIN, no "press Enter".

### Options that matter

Verified against the real `pam_u2f` on Debian 13 (2026-12-20), without a
key, where it can be checked that way:

| Option | Effect here | `make doctor` |
|---|---|---|
| `userpresence=0` | No touch is asked (per the pam_u2f docs; needs a real key to observe): a registered key that is merely plugged in authenticates, so anything running as you could sudo silently. | `✗` |
| `pinverification=1`, `interactive` | `pam_u2f` asks for input `fido-auth` can't give, so FIDO always fails and you always get the password. | `!` |
| `nouserok` | Users without a key: `pam_u2f` stands aside instead of failing. Verified: with the worker's one rule they are still refused. | `!` |
| `cue`, `debug`, ... | Harmless. | `✓` |

Without `nouserok`, a user with no mapping file or no entry is refused
(verified), so FIDO falls back to the password.

## 7. `/etc/u2f_mappings`: the registered keys

The file `fido-worker`'s `authfile=` names. One line per user:

```
alice:<credential>:<credential>
```

Each credential (key handle, public key, algorithm, flags) is made by
`pamu2fcfg` with the key plugged in and touched. It holds no secrets (only
public keys), but **who can change it decides who gets sudo**: anyone who can
write it can register a key of their own. So it must be root-owned and not
writable by anyone else. That is also why the worker names this central
file instead of each user's own `~/.config/Yubico/u2f_keys` (step 5).

Verified against the real `pam_u2f` (2026-12-20): a missing file, or a user
with no line in it, is refused, so FIDO falls back to the password.

Register **two keys**: with one, losing it means password only until you
register a new one.

### Registering a key: `make enroll`

With the key plugged in:

```sh
make enroll        # touch the key when it blinks; then again for the second key
make doctor        # the table shows the new key
```

1. `pamu2fcfg -u <you>` (installed by `make install`) runs **as you** and prints one credential line for
   this host (`pam://<hostname>`, which `pam_u2f` uses by default).
2. `sudo tools/enroll <you>` adds it to `/etc/u2f_mappings`: to your existing
   line if you have one, else as a new line. It refuses anything but exactly
   one credential for exactly you, refuses a key that is already registered,
   backs the file up first, replaces it in one step and keeps its mode
   (new file: `0644`, root-owned). It never removes keys.

Under `sudo make enroll`, "you" is still you (`SUDO_USER`), not root.
`ENROLL_USER=name` registers a key for another user. Like `make install`,
it first checks that sudo is not locked out.

**Checked:** `make doctor` lists **every record** as a table, in every
mode, and marks you (`SUDO_USER` under sudo, so `sudo make doctor` means
you, not root). Public keys are never printed; key handles are shortened:

```
Registered keys in /etc/u2f_mappings: 2 users, 3 keys
  i (you)  2 keys  es256  +presence      vQ8xZ2…E5fG
                   es256  +presence      Hj6KlM…89ab
  alice    1 key   eddsa  +presence+pin  Zz9yXw…3gFe
! Only 1 key registered for alice: register a backup key
```

If the file is readable by root only (a sensible mode, `pam_u2f` runs as
root), plain `make doctor` says so; `sudo make doctor` shows the table.

| Check | Message |
|---|---|
| Exists | Not flagged: a missing file just means nobody is registered yet (`V=1`: `· … does not exist yet`). `make enroll` creates it. |
| Writable (as root) | `✗ … cannot be written` / `cannot be created`: `make enroll` could not add keys |
| Root-only | `✗ … is writable by non-root` (or not owned by root) |
| Any keys at all | Not flagged (`V=1`: `· No keys registered in … yet`) |
| Per user | `! Only 1 key registered for <user>: register a backup key`; `! <user> has 2 lines …: keep one line per user` |
| You | Not flagged (`V=1`: `· No key registered for <you> (you) yet: make enroll adds one`) |
