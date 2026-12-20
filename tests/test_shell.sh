#!/bin/sh
# Offline tests for `make shell`: the host's FIDO keys are always passed to
# the container. A fake engine prints its arguments instead of running
# anything; a fake fido2-token stands in for plugged-in keys.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
status=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; printf '%s\n' "$out" | sed 's/^/    /'; status=1; }
has() { printf '%s\n' "$out" | grep -qF -- "$1"; }

engine=$tmp/engine
printf '#!/bin/sh\necho "ENGINE $*"\n[ "$1" != run ] || exit "${FAKE_EXIT:-0}"\n' > "$engine"
keys=$tmp/fido2-token
cat > "$keys" <<'EOF'
#!/bin/sh
[ "$1" = -L ] || exit 2
printf '%s\n' "${FAKE_KEYS:-}" | sed '/^$/d'
EOF
chmod +x "$engine" "$keys"
shell() { out=$(env "$@" make -s -C "$REPO" shell ENGINE="$engine" FIDO2_TOKEN="$keys" 2>&1); }

shell FAKE_KEYS='/dev/hidraw3: vendor=0x1050, product=0x0407 (Yubico YubiKey)
/dev/hidraw7: vendor=0x096e, product=0x0858 (FT ePass FIDO)'
if has '--device /dev/hidraw3' && has '--device /dev/hidraw7'; then
    pass 'every FIDO key on the host is passed to the container'
else
    fail 'every FIDO key on the host is passed to the container'
fi
if has 'FIDO keys for the container: /dev/hidraw3 /dev/hidraw7'; then
    pass 'says which keys it passes'
else
    fail 'says which keys it passes'
fi
if has '-e RUN_AS=tester' && ! has '--user'; then
    pass 'the container starts as root and switches to RUN_AS itself'
else
    fail 'the container starts as root and switches to RUN_AS itself'
fi
if has '-v '"$REPO"':/src:ro'; then
    pass 'the repo is still mounted read-only'
else
    fail 'the repo is still mounted read-only'
fi

shell FAKE_KEYS=
if ! has '--device' && has 'No FIDO key found on this host: plug it in, then run make shell again'; then
    pass 'no key plugged in: still opens, and says so'
else
    fail 'no key plugged in: still opens, and says so'
fi

out=$(make -s -C "$REPO" shell ENGINE="$engine" FIDO2_TOKEN=/nonexistent 2>&1)
if ! has '--device' && has 'fido2-token is not installed on this host'; then
    pass 'no fido2-token on the host: still opens, and says so'
else
    fail 'no fido2-token on the host: still opens, and says so'
fi

shell FAKE_KEYS= RUN_AS=root
out=$(make -s -C "$REPO" shell ENGINE="$engine" FIDO2_TOKEN="$keys" RUN_AS=root 2>&1)
if has '-e RUN_AS=root'; then pass 'RUN_AS=root reaches the container'; else fail 'RUN_AS=root reaches the container'; fi

# The image's entrypoint makes the passed keys usable by the shell's user,
# then switches to it. It is only parsed here; it runs inside the image.
entry=$REPO/tools/container/entrypoint
if sh -n "$entry" 2>/dev/null && grep -q 'ENTRYPOINT \["/usr/local/sbin/entrypoint"\]' "$REPO/tools/container/Dockerfile" &&
   ! grep -q '^USER ' "$REPO/tools/container/Dockerfile"; then
    pass 'the image starts the entrypoint as root'
else
    out=; fail 'the image starts the entrypoint as root'
fi
if grep -q 'pamu2fcfg' "$REPO/tools/container/Dockerfile"; then
    pass 'the image has pamu2fcfg for make enroll'
else
    out=; fail 'the image has pamu2fcfg for make enroll'
fi

# Leaving the shell: its exit code is that of your last command (130 after
# Ctrl+C); that is not a failure. Only 125-127 are the engine's own errors.
for c in 0 1 2 130; do
    shell FAKE_EXIT=$c; code=$?
    out=$(env FAKE_EXIT=$c make -s -C "$REPO" shell ENGINE="$engine" FIDO2_TOKEN="$keys" 2>&1); code=$?
    if [ "$code" -eq 0 ] && ! has 'Error'; then pass "shell exit $c is not an error"; else fail "shell exit $c is not an error"; fi
done
for c in 125 126 127; do
    out=$(env FAKE_EXIT=$c make -s -C "$REPO" shell ENGINE="$engine" FIDO2_TOKEN="$keys" 2>&1); code=$?
    if [ "$code" -ne 0 ]; then pass "engine error $c fails make shell"; else fail "engine error $c fails make shell"; fi
done

exit $status
