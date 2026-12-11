#!/bin/bash
# A Release build must not carry com.apple.security.get-task-allow: with it, another
# process of the same user can attach to the app, its helper or its agents.
#
# usage: release-has-no-debug-entitlement.sh /path/to/AppleCleaner.app
set -u
. "$(dirname "$0")/lib.sh"
require_app "${1:-}"

checked=0
bad=0
while IFS= read -r file; do
    /usr/bin/file -b "$file" | grep -q 'Mach-O.*executable' || continue
    checked=$((checked + 1))
    entitlements="$(/usr/bin/codesign -d --entitlements - --xml "$file" 2>/dev/null | tr -d ' \n\t')"
    case "$entitlements" in
        *"get-task-allow</key><true/>"*)
            echo "get-task-allow is set on: $file" >&2
            bad=$((bad + 1))
            ;;
    esac
done < <(find "$APP/Contents" -type f -perm +111)

[ "$checked" -ge 4 ] || fail "only $checked executables found (app, helper, Sentinel and FinderOpen expected)"
[ "$bad" -eq 0 ] || fail "$bad of $checked executables carry get-task-allow"
pass "none of the $checked executables carries get-task-allow"
