#!/bin/sh
# Offline tests for install.sh (the one-command installer around
# `make install`). A fake os-release and fake git/make/pacman/paru on a
# private PATH; sudo replaced by echo. Nothing is installed.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; printf '%s\n' "$out" | sed 's/^/    /'; status=1; }
has() { printf '%s\n' "$out" | grep -qF -- "$1"; }
expect() { name=$1; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }

# A private PATH: only what install.sh may use, plus fakes that print what
# they would do. FAKE_MISSING lists commands to leave out.
bin=$tmp/bin
fakes() {
    rm -rf "$bin"; mkdir -p "$bin"
    for tool in sed tr; do ln -s "$(command -v "$tool")" "$bin/$tool"; done
    for tool in git make pacman paru apt-get; do
        case " ${FAKE_MISSING:-} " in *" $tool "*) continue ;; esac
        cat > "$bin/$tool" <<EOF
#!/bin/sh
echo "WOULD-RUN $tool \$*"
# A clone creates a checkout, so the next step can use it.
[ "$tool \$1" != "git clone" ] || { $(command -v mkdir) -p "\$3"; $(command -v mkdir) -p "\$3/pam"; : > "\$3/Makefile"; : > "\$3/pam/fido-prompt"; }
[ "$tool" != make ] || exit "\${FAKE_MAKE_EXIT:-0}"
EOF
        chmod +x "$bin/$tool"
    done
    for tool in ${FAKE_EXTRA:-}; do printf '#!/bin/sh\n' > "$bin/$tool"; chmod +x "$bin/$tool"; done
}
os() { printf '%s\n' "$@" > "$tmp/os-release"; }
# run [ENV...]: run the repo's install.sh as a file (inside the checkout).
run() {
    fakes
    out=$(env PATH="$bin" OS_RELEASE="$tmp/os-release" SUDO='echo WOULD-RUN' \
          HOME="$tmp/home" "$@" /bin/sh "$REPO/install.sh" 2>&1); code=$?
}
# piped [ENV...]: like `curl ... | sh`: the script arrives on stdin.
piped() {
    fakes
    out=$(env PATH="$bin" OS_RELEASE="$tmp/os-release" SUDO='echo WOULD-RUN' \
          HOME="$tmp/home" "$@" /bin/sh < "$REPO/install.sh" 2>&1); code=$?
}

# Debian 13, inside the checkout, git and make present.
os 'ID=debian' 'VERSION_ID="13"'
run
expect 'debian: exits 0' [ "$code" -eq 0 ]
expect 'debian: runs make install in this checkout' has "WOULD-RUN make -C $REPO install"
expect 'debian: installs nothing itself when git and make exist' sh -c '! printf "%s\n" "$1" | grep -q apt-get' _ "$out"
expect 'debian: says where @include fido goes' has '"@include fido" before "@include common-auth"'
expect 'debian: then make enroll and make doctor (from any folder)' sh -c 'printf "%s\n" "$1" | grep -qF "make -C $2 enroll" && printf "%s\n" "$1" | grep -qF "make -C $2 doctor"' _ "$out" "$REPO"
expect 'debian: keep a root shell open' has 'root shell'
expect 'ends with an empty line' sh -c '[ -z "$(printf "%s\n" "$1" | tail -n 1)" ]' _ "$out
"
FAKE_MISSING=git run
expect 'debian: installs a missing git' has 'WOULD-RUN apt-get install git'
FAKE_MISSING='git make' run
expect 'debian: installs missing git and make together' has 'WOULD-RUN apt-get install git make'

# Other systems are refused before anything runs.
for release in "ID=debian
VERSION_ID=\"12\"" 'ID=ubuntu
VERSION_ID="24.04"' 'ID=fedora'; do
    printf '%s\n' "$release" > "$tmp/os-release"
    run
    if [ "$code" -ne 0 ] && ! has 'WOULD-RUN' && has 'Debian 13 and CachyOS only'; then
        pass "refused: $(printf '%s' "$release" | tr '\n' ' ')"
    else
        fail "refused: $(printf '%s' "$release" | tr '\n' ' ')"
    fi
done

# CachyOS (Arch-based): everything make install needs comes from pacman,
# pamtester from the AUR through paru or yay.
os 'NAME="CachyOS Linux"' 'ID=cachyos' 'ID_LIKE=arch'
FAKE_MISSING=pamtester run
expect 'cachyos: exits 0' [ "$code" -eq 0 ]
expect 'cachyos: pacman installs the rest' has 'WOULD-RUN pacman -S --needed git make go pam-u2f libfido2'
expect 'cachyos: paru installs pamtester (as you)' has 'WOULD-RUN paru -S --needed pamtester'
expect 'cachyos: then make install' has "WOULD-RUN make -C $REPO install"
expect 'cachyos: Arch PAM line' has '"auth include fido" before "auth include system-auth"'
FAKE_EXTRA=pamtester run
expect 'cachyos: pamtester present: no AUR step' sh -c '! printf "%s\n" "$1" | grep -q "paru"' _ "$out"
FAKE_MISSING='paru' run
if [ "$code" -ne 0 ] && has 'pamtester is in the AUR' && ! has 'WOULD-RUN make'; then
    pass 'cachyos: no AUR helper: stops and says how'
else
    fail 'cachyos: no AUR helper: stops and says how'
fi

# Piped (curl ... | sh): no checkout, so clone into DEST, then install.
os 'ID=debian' 'VERSION_ID=13'
piped DEST="$tmp/home/src/security"
expect 'piped: clones the repo' has "WOULD-RUN git clone https://github.com/axjab/security.git $tmp/home/src/security"
expect 'piped: installs from the clone' has "WOULD-RUN make -C $tmp/home/src/security install"
piped
expect 'piped: default DEST is ~/src/security' has "WOULD-RUN make -C $tmp/home/src/security install"
expect 'piped: existing clone is updated, not cloned again' has "WOULD-RUN git -C $tmp/home/src/security pull --ff-only"

# A failed make install fails the installer; no "next steps" then.
FAKE_MAKE_EXIT=2 run
if [ "$code" -ne 0 ] && ! has 'enroll' && ! has 'Installed.'; then
    pass 'make install failure fails install.sh'
else
    fail 'make install failure fails install.sh'
fi

exit $status
