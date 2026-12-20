#!/bin/sh
# Offline tests for `make help`: narrow-terminal wrapping and colour rules.
set -u

REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
status=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/    /'; status=1; }

help_at() { COLUMNS=$1 make -s -C "$REPO" help 2>&1; }

# Every target with a `## description` is listed.
out=$(help_at 80)
missing=
for t in $(grep -E '^[a-zA-Z_-]+:.*## ' "$REPO/Makefile" | cut -d: -f1); do
    printf '%s\n' "$out" | grep -qE "^  $t( |\$)" || missing="$missing $t"
done
if [ -z "$missing" ]; then pass 'every documented target is listed'
else fail 'every documented target is listed' "missing:$missing"; fi

# No line is wider than the terminal, down to 40 columns.
for cols in 80 60 40; do
    out=$(help_at "$cols")
    wide=$(printf '%s\n' "$out" | awk -v w="$cols" 'length($0) > w')
    if [ -z "$wide" ]; then pass "no line wider than $cols columns"
    else fail "no line wider than $cols columns" "$wide"; fi
done

# Wide terminals are capped at 80 columns, so lines stay readable.
wide=$(help_at 200 | awk 'length($0) > 80')
if [ -z "$wide" ]; then pass 'wide terminals are capped at 80 columns'
else fail 'wide terminals are capped at 80 columns' "$wide"; fi

# The notes in parentheses become a bullet each, and wrapping loses no
# words (compare with all whitespace collapsed).
out=$(help_at 40)
flat=$(printf '%s\n' "$out" | tr -s ' \n' '  ')
if printf '%s\n' "$out" | grep -qE '^ +- uses sudo$' &&
   printf '%s\n' "$flat" | grep -qF -- '- never edits /etc/pam.d/sudo uninstall' &&
   printf '%s\n' "$flat" | grep -qF 'install the FIDO PAM files - uses sudo'; then
    pass 'install notes are shown'
else
    fail 'install notes are shown' "$out"
fi

# Piped output (not a terminal) has no escape codes.
if help_at 80 | grep -q "$(printf '\033')"; then
    fail 'no colour when not a terminal'
else
    pass 'no colour when not a terminal'
fi

exit $status
