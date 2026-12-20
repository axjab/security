# YubiKey touch notifications

One **systemd user service** for the upstream `yubikey-touch-detector` and the existing `tty-notify` terminal broadcaster. No `socat`, socket-listener service, or `.deb` package is included.

## Layout

```text
yubikey-touch/
├── install.sh
├── README.md
└── usr/
    ├── lib/
    │   └── systemd/user/yubikey-touch.service
    └── libexec/yubikey-touch-daemon
```

The executable and unit are staged in their intended final filesystem locations for a future Debian package.

## Requirements

- `yubikey-touch-detector` already installed and working
- `tty-notify` installed and accessible (`tty-notify -l info 'Test'`)
- Bash, systemd user manager, and `sudo` (for the temporary installer only)
- A Linux desktop notification service for popups

Proposed Debian package dependencies: `bash`, `yubikey-touch-detector`, and the package that provides `tty-notify`. These are not copied or vendored in this directory.

For eventual Debian packaging, declare dependencies instead of copying third-party binaries; ship the two files under `usr/` and enable the user service through your preferred packaging policy.

## Installation (manual test, one command)

Run **as your ordinary desktop user**, with no other manually running detector:

```bash
./install.sh
```

The installer uses `sudo` to copy the two files to system directories, reloads your user systemd manager, then enables and starts `yubikey-touch.service`. If the upstream `yubikey-touch-detector.service` or `.socket` is enabled or active, it **stops and disables** those conflicting user units. Nothing changes on the YubiKey itself. Note that stopping the manually launched detector remains a separate manual step.

The service starts at **user login** and restarts if it exits. It is *not* a system-wide daemon that starts before login. Systemd manages the detector and handler together. Desktop notifications rely on the graphical notification service being available in the user session.

## Check and troubleshoot

```bash
systemctl --user status yubikey-touch.service
journalctl --user -u yubikey-touch.service -f
```

Wait until the cached touch interval has elapsed, then run a known GPG decryption requiring card touch. Expected: desktop popup and `tty-notify` message for `GPG_1`. `GPG_0` and repeated cached decryptions do not trigger another terminal alert. Event detection for U2F/HMAC is enabled by upstream but **not yet tested** in this setup.

Stop or disable with:

```bash
systemctl --user disable --now yubikey-touch.service
```

Persistent changes: two installed files, enabled user unit, and potential disabling of conflicting upstream user service/socket. No key, PIN, or hardware settings modified. Deployment and real-host service persistence have **not** been verified by the author; only the underlying detector and standalone listener were previously tested.

## Dependencies and provenance

[Upstream README](https://github.com/max-baz/yubikey-touch-detector) documents `--notify` and `--stdout`. The latter emits one newline-terminated event per line (verified from upstream Go implementation as packaged in Debian Sources). This avoids the socket protocol's separate subscriber and the `socat` dependency.
