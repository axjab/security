#!/usr/bin/env bash
# For manual deployment; a future Debian package would install the same usr/ tree.
set -euo pipefail

if [[ $(id -u) -eq 0 ]]; then
    echo 'Run as the desktop user (without sudo); this script invokes sudo only for file installation.' >&2
    exit 1
fi

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

for cmd in sudo systemctl yubikey-touch-detector tty-notify; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        printf 'Missing dependency: %s\n' "$cmd" >&2
        exit 1
    fi
done

# Install files first so a failed sudo operation leaves any existing detector alone.
sudo install -Dm755 "$root/usr/libexec/yubikey-touch-daemon" /usr/libexec/yubikey-touch-daemon
sudo install -Dm644 "$root/usr/lib/systemd/user/yubikey-touch.service" /usr/lib/systemd/user/yubikey-touch.service

# Do not let the upstream daemon and this integrated daemon both proxy gpg-agent.
for unit in yubikey-touch-detector.service yubikey-touch-detector.socket; do
    if systemctl --user is-active --quiet "$unit" || \
       systemctl --user is-enabled --quiet "$unit" 2>/dev/null; then
        printf 'Disabling conflicting upstream unit: %s\n' "$unit"
        systemctl --user disable --now "$unit"
    fi
done

systemctl --user daemon-reload
systemctl --user enable --now yubikey-touch.service
systemctl --user --no-pager --full status yubikey-touch.service
