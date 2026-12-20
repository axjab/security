# How sudo reaches FIDO

What happens, in order, when you type `sudo <command>`, and what PAM does
when a piece is wrong. Every "verified" result comes from the real libpam
and `pam_u2f` on Debian 13. `make doctor` checks each step it can; `make
doctor V=1` lists its checks under these same step numbers.

## Reading make doctor

It shows the **connected keys** first: numbered, with name, USB ID, serial
(if the key exposes one) and port, then what `fido2-token -I` reports.
Next come the **registered keys**, then anything that needs attention:

- `✗` a problem, usually with a `fix:` or `see:` line under it
- `!` works, but probably not how you want it
- `·` worth knowing, nothing to fix

It reads files only. It runs itself through `sudo` to see root-only files,
and if `sudo` is unavailable it runs without it and says so.

## 1. sudo and sudoers

`/etc/sudoers` decides whether you must authenticate at all. A `NOPASSWD`
rule skips PAM, and with it FIDO. After a successful authentication, sudo
skips it again for 15 minutes, so run `sudo -k` before testing. Only then
does sudo call PAM, with the service `sudo` (`sudo-i` for `sudo -i`).

Doctor cannot read sudoers (it is root-only): check it with `sudo -l`.

## 2. /etc/pam.d/sudo

Two lines matter, in this order:

```
@include fido          # try FIDO first (step 3)
@include common-auth   # then the password
```

On Arch (CachyOS) they read `auth include fido` and `auth include
system-auth`. With `fido` after the password line, the password is asked
first. Without the password line, a FIDO failure leaves no way in. On
Debian, `sudo -i` uses `/etc/pam.d/sudo-i`, which has no `fido`, so
`sudo -i` asks for the password only.

Nothing in this repo edits these files: you add the line by hand.

## 3. /etc/pam.d/fido

```
auth [success=ignore default=1] pam_exec.so quiet quiet_log seteuid /usr/local/libexec/fido-prompt 9
auth [success=done default=ignore] pam_exec.so quiet quiet_log seteuid /usr/local/libexec/fido-auth
```

1. **The gate** (step 4). If it fails, `default=1` skips rule 2.
2. **`fido-auth`** (step 5). Success ends PAM's work: sudo is in. Anything
   else falls through to the password.

**`seteuid`** makes `pam_exec` run both as root. Without it, they run as
you (sudo's real user), and `fido-auth` refuses, silently, so sudo goes
straight to the password. A `fido-auth` running as you could also be
tampered with.

Verified, with `sudo` including `fido` then the password:

| `/etc/pam.d/fido` | Result |
|---|---|
| as above | key works; otherwise correct password in, wrong one out |
| missing (any rule type includes it) | correct password refused: **sudo locked** (`unable to initialize PAM: Critical error`) |
| only comments | FIDO off, password works |
| a jump past its last rule | **jumps into the password rules** (below) |

PAM treats `@include` as if the lines were pasted in place. So with
Debian's `common-auth` (password, `requisite pam_deny`, `pam_permit`) and no
key plugged in:

| Gate rule | Skips | Result |
|---|---|---|
| `default=1` | `fido-auth` | password asked |
| `default=2` | `fido-auth`, the password | refused without asking: **locked** |
| `default=3` | `fido-auth`, the password, `pam_deny` | **sudo with no password** |

Hence:
- `make install` creates `fido` before anything includes it.
- `make uninstall` refuses while anything still does.
- `make install` stops with recovery steps if sudo is already locked.
- Recount the jumps whenever a rule changes.

## 4. The gate: fido-prompt

It runs as root, with a timeout (`9`; 1 to 30 seconds), and decides whether
trying FIDO makes sense. It never authenticates anything.

- **No key registered for you** (step 7): it skips FIDO at once, saying so
  if a key is plugged in.
- **A FIDO key ready** (any vendor, per `fido2-token -L`): on to
  `fido-auth`.
- **No key:** `KEY REQUIRED [9s]`. A freshly plugged key must look ready on
  3 polls in a row.
- **Timeout:** the password. **Ctrl+C:** `Key skipped`, then the password.

Verified: a missing or non-executable gate is skipped; the password works.
The real risk is who can write it: it runs as root on every sudo, so it
and its folder must be writable by root only.

## 5. fido-auth and fido-worker

`fido-auth` is the only step that can say yes, and it doesn't check the key
itself:

1. It refuses unless it runs as root, with `PAM_USER` set and `PAM_TTY` a
   real terminal.
2. It puts the terminal in raw mode, to see Ctrl+C itself (sudo may ignore
   the signal).
3. It runs `pamtester fido-worker <user> authenticate` in its own session.
   `/etc/pam.d/fido-worker` holds one rule:
   `auth required pam_u2f.so authfile=/etc/u2f_mappings`.
4. It shows `TOUCH THE KEY` and waits up to 30 seconds:
   - `pamtester` succeeds: `KEY ACCEPTED`, sudo is in.
   - `pamtester` fails: `WRONG KEY`, then the password.
   - Ctrl+C or timeout: it kills `pamtester`, shows `Key skipped`, then
     the password.
5. It restores the terminal on every path.

The detour exists because `pam_u2f` called directly inside sudo's PAM
stack can't be interrupted while it waits for a touch.

Verified:
- **A missing `fido-auth`** is skipped; the password works.
- **A missing `fido-worker`** is a trap: PAM silently uses
  `/etc/pam.d/other` instead. Debian's `other` asks for the password, which
  `pamtester` can't answer, so it's safe by luck. A permissive `other`
  would let any key through.

So `fido-worker` must stay exactly one rule:
- **`required`**, not `sufficient` or `optional`;
- **no includes;**
- **`authfile=`** pointing at a root-owned file. Without it, `pam_u2f` reads
  `~/.config/Yubico/u2f_keys`, which anything running as you could change.

## 6. pam_u2f

It reads the credentials registered for you from `authfile=`. Then it asks
the key to sign a challenge for this host (`pam://<hostname>`), which makes
the key blink. Once you touch it, it checks the signature. So a key works
only for the host and user it was registered on.

`pamtester` gives `pam_u2f` no input. This setup is touch-only: no PIN and
no "press Enter".

| Option | Effect here |
|---|---|
| `userpresence=0` | no touch asked: a plugged-in key is enough (per the docs). Doctor: `✗`. |
| `pinverification=1`, `interactive` | asks for input it can't get: FIDO always fails. Doctor: `!`. |
| `nouserok` | verified harmless with one rule (still refused). Doctor: `!`. |

## 7. /etc/u2f_mappings

One line per user: `alice:<credential>:<credential>`. Credentials hold
public keys only, but whoever can change this file decides who gets sudo,
so it must be root-owned and writable by root only.

Verified: a missing file, or no line for you, is refused, so it's the
password. Register two keys, so losing one isn't a lock-out from FIDO:

```sh
make enroll     # touch the key when it blinks; repeat for the second key
make doctor     # the key table shows it
```

`pamu2fcfg -u <you>` runs as you. Then `tools/enroll`, through sudo, adds
the credential to your line: exactly one, never a duplicate, with a
backup first. Under `sudo make enroll`, "you" is still you, not root.
