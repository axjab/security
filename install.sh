#!/bin/sh
# Install the FIDO sudo setup on this machine (Debian 13 or CachyOS).
#
#   curl -fsSL https://raw.githubusercontent.com/axjab/security/master/install.sh | sh
#   sh install.sh        (from a checkout)
#
# A thin wrapper around `make install`, the one canonical way to install:
# it installs what that needs to run, gets the repo if it isn't run from
# one, and runs `make install`. It never edits PAM files and never registers
# keys: it prints those steps for you.
#
# DEST: where to clone when not run from a checkout (default ~/src/security).
set -eu
trap 'echo' EXIT    # end with an empty line, so the next prompt stands apart

REPO_URL=${REPO_URL:-https://github.com/axjab/security.git}
DEST=${DEST:-$HOME/src/security}
OS_RELEASE=${OS_RELEASE:-/etc/os-release}    # tests point this elsewhere
SUDO=${SUDO-sudo}

die() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# 1. Which system. os-release is read, not sourced (sourcing runs it).
[ -r "$OS_RELEASE" ] || die "cannot read $OS_RELEASE"
field() { sed -n "s/^$1=//p" "$OS_RELEASE" | tr -d '"' | sed -n 1p; }
id=$(field ID) version=$(field VERSION_ID)
case $id in
    debian) [ "$version" = 13 ] || die "Debian ${version:-?} is not supported: Debian 13 and CachyOS only" ;;
    cachyos) ;;
    *) die "${id:-this system} is not supported: Debian 13 and CachyOS only" ;;
esac

# 2. What make install needs to run.
case $id in
    debian)
        # make install installs the rest itself (Go, the FIDO packages).
        missing=
        have git || missing=git
        have make || missing="${missing:+$missing }make"
        [ -z "$missing" ] || $SUDO apt-get install $missing
        ;;
    cachyos)
        # make install installs packages with apt-get, which CachyOS lacks:
        # install everything here, so it finds nothing missing.
        $SUDO pacman -S --needed git make go pam-u2f libfido2
        if ! have pamtester; then
            # pamtester is in the AUR; AUR helpers run as you, not root.
            if have paru; then paru -S --needed pamtester
            elif have yay; then yay -S --needed pamtester
            else die 'pamtester is in the AUR: install it (e.g. paru -S pamtester), then run install.sh again'
            fi
        fi
        ;;
esac

# 3. The repo: this checkout, or a clone in DEST.
case $0 in */*) here=${0%/*} ;; *) here=. ;; esac
if [ -f "$here/Makefile" ] && [ -f "$here/pam/fido-prompt" ]; then
    repo=$(cd -- "$here" && pwd)
elif [ -f "$DEST/Makefile" ] && [ -f "$DEST/pam/fido-prompt" ]; then
    repo=$DEST
    git -C "$repo" pull --ff-only
else
    git clone "$REPO_URL" "$DEST"
    repo=$DEST
fi

# 4. Install.
make -C "$repo" install

# 5. What stays manual.
case $id in
    debian) line='"@include fido" before "@include common-auth"' ;;
    cachyos) line='"auth include fido" before "auth include system-auth"' ;;
esac
printf '%s\n' '' \
    'Installed. What stays manual (keep a root shell open while you do it):' \
    "  1. In /etc/pam.d/sudo, add $line" \
    "  2. Register your keys:  make -C $repo enroll   (once per key)" \
    "  3. Check:               make -C $repo doctor" \
    '  4. Try it:              sudo -k; sudo -v'
