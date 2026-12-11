#!/bin/bash
# The hidden `ask-password` subcommand hands the administrator password to sudo.
# It must not answer to anything else, and the password must never travel through
# distributed notifications (any process of the session can observe and post them).
#
# No password is typed or read here: the second part only runs once the build no
# longer contains the notification path, and a correct build refuses at once.
#
# usage: askpass-refuses-direct-call.sh /path/to/PwareCleaner.app
set -u
. "$(dirname "$0")/lib.sh"
require_app "${1:-}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Static: the notification names must be gone from the binary.
if /usr/bin/strings -a "$BIN" | grep -q 'PwareCleaner\.passwordRe\(quest\|sponse\)'; then
    fail "the binary still contains the password notification names"
fi
pass "no password notification name in the binary"

# 2. Called by something that is not /usr/bin/sudo: refuse, print nothing.
run_with_timeout 15 "$WORK/direct.txt" "$BIN" ask-password
code=$?
[ "$code" -ne 124 ] || fail "ask-password was still running after 15 s (a dialog is probably open)"
[ "$code" -ne 0 ] || fail "ask-password exited 0 when called directly"
[ ! -s "$WORK/direct.txt" ] || fail "ask-password printed something when called directly"
pass "ask-password refuses a direct call (exit $code, nothing printed)"

run_with_timeout 15 "$WORK/script.txt" "$APP/Contents/Resources/askpass.sh"
code=$?
[ "$code" -ne 124 ] || fail "askpass.sh was still running after 15 s (a dialog is probably open)"
[ "$code" -ne 0 ] || fail "askpass.sh exited 0 when called outside sudo"
[ ! -s "$WORK/script.txt" ] || fail "askpass.sh printed something when called outside sudo"
pass "askpass.sh refuses a call from outside sudo (exit $code, nothing printed)"
