#!/bin/sh
# Offline tests for `make build` (the Go fido-auth). No sudo, no key.
# Behaviour parity with the Python fido-auth is tested separately.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/    /'; status=1; }

if ! command -v go >/dev/null 2>&1; then
    echo 'SKIP make build tests (go is not installed; needed only to build)'
    exit 0
fi

out=$(make -s -C "$REPO" build BUILD_DIR="$tmp/build" 2>&1); code=$?
bin=$tmp/build/fido-auth
if [ "$code" -eq 0 ] && [ -x "$bin" ]; then
    pass 'make build produces an executable fido-auth'
else
    fail 'make build produces an executable fido-auth' "$out"
    exit 1
fi

# BUILD_DIR from the environment counts too (the test container sets it,
# because the repo is mounted read-only there).
out=$(BUILD_DIR="$tmp/from-env" make -s -C "$REPO" build 2>&1)
if [ -x "$tmp/from-env/fido-auth" ]; then
    pass 'BUILD_DIR from the environment is used'
else
    fail 'BUILD_DIR from the environment is used' "$out"
fi

# A build folder that can't be created gets a clear message, not just mkdir's.
if [ "$(id -u)" -ne 0 ]; then
    mkdir "$tmp/ro" && chmod 555 "$tmp/ro"
    out=$(make -s -C "$REPO" build BUILD_DIR="$tmp/ro/build" 2>&1); code=$?
    if [ "$code" -ne 0 ] && printf '%s\n' "$out" | grep -qF 'BUILD_DIR=/tmp/build'; then
        pass 'unwritable build folder: says how to build elsewhere'
    else
        fail 'unwritable build folder: says how to build elsewhere' "exit $code: $out"
    fi
    chmod 755 "$tmp/ro"
fi

# Static: nothing to install at runtime, not even libc.
if ldd "$bin" 2>&1 | grep -Eq 'not a dynamic executable|statically linked'; then
    pass 'fido-auth is statically linked'
else
    fail 'fido-auth is statically linked' "$(ldd "$bin" 2>&1)"
fi

# Only the standard library: go.mod has no require lines and there is no go.sum.
if ! grep -q '^require' "$REPO/fido-auth/go.mod" && [ ! -e "$REPO/fido-auth/go.sum" ]; then
    pass 'no third-party Go modules'
else
    fail 'no third-party Go modules' "$(cat "$REPO/fido-auth/go.mod")"
fi

out=$(cd "$REPO/fido-auth" && GOTOOLCHAIN=local go vet ./... 2>&1)
if [ $? -eq 0 ]; then pass 'go vet is clean'; else fail 'go vet is clean' "$out"; fi

# Black box, as a normal user: it must refuse quietly with exit 1, like the
# Python version (not root, or missing/odd PAM_USER and PAM_TTY).
refuses() {  # refuses NAME ENV...
    name=$1; shift
    out=$(env -i "$@" "$bin" </dev/null 2>&1); code=$?
    if [ "$code" -eq 1 ] && [ -z "$out" ]; then
        pass "$name"
    else
        fail "$name" "exit $code, output: $out"
    fi
}
if [ "$(id -u)" -ne 0 ]; then
    refuses 'refuses when not root' PAM_USER=nobody PAM_TTY=/dev/pts/0
fi
refuses 'refuses without PAM_USER' PAM_TTY=/dev/pts/0
refuses 'refuses an odd PAM_TTY' PAM_USER=nobody PAM_TTY=/dev/null

exit $status
