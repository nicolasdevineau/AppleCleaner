#!/bin/bash
# A Release build must not carry com.apple.security.get-task-allow: with it, another
# process of the same user can attach to the app, its helper or its agents.
#
# usage: release-has-no-debug-entitlement.sh /path/to/AppleCleaner.app
set -u
. "$(dirname "$0")/lib.sh"
require_app "${1:-}"

ERR="$(mktemp)"
trap 'rm -f "$ERR"' EXIT

checked=0
bad=0
unreadable=0
while IFS= read -r file; do
    /usr/bin/file -b "$file" | grep -q 'Mach-O.*executable' || continue
    checked=$((checked + 1))
    # codesign must be able to read the signature: in a sandboxed shell it answers
    # "invalid entitlements blob" and an empty result would look like a pass.
    if ! raw="$(/usr/bin/codesign -d --entitlements - --xml "$file" 2>"$ERR")" || grep -qi 'invalid' "$ERR"; then
        echo "cannot read the entitlements of: $file ($(tr '\n' ' ' < "$ERR"))" >&2
        unreadable=$((unreadable + 1))
        continue
    fi
    entitlements="$(printf '%s' "$raw" | tr -d ' \n\t')"
    case "$entitlements" in
        *"get-task-allow</key><true/>"*)
            echo "get-task-allow is set on: $file" >&2
            bad=$((bad + 1))
            ;;
    esac
done < <(find "$APP/Contents" -type f -perm +111)

[ "$checked" -ge 4 ] || fail "only $checked executables found (app, helper, Sentinel and FinderOpen expected)"
[ "$unreadable" -eq 0 ] || fail "the entitlements of $unreadable of $checked executables could not be read (run outside a sandboxed shell)"
# The app always has entitlements (its app group, see AppleCleaner.entitlements): proof that
# reading works. Not its application identifier: without a provisioning profile it has none.
/usr/bin/codesign -d --entitlements - --xml "$BIN" 2>/dev/null | grep -q 'com.apple.security.application-groups' \
    || fail "the app's own entitlements could not be read (run outside a sandboxed shell)"
[ "$bad" -eq 0 ] || fail "$bad of $checked executables carry get-task-allow"
pass "none of the $checked executables carries get-task-allow"
