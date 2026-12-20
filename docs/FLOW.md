# How `sudo` reaches FIDO

What happens, in order, when you type `sudo <command>`. Each section is one
step; `make doctor` checks the steps that can be checked without root.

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
