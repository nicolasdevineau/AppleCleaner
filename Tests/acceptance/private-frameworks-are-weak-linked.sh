#!/bin/bash
# The app uses three private system frameworks (PackageKit, CommerceKit, StoreFoundation).
# Linked the ordinary way, the app could not start at all on a macOS version that no longer
# ships one of them. Weak-linked, it starts and only the features that need them are off.
#
# usage: private-frameworks-are-weak-linked.sh /path/to/PwareCleaner.app
set -u
. "$(dirname "$0")/lib.sh"
require_app "${1:-}"

# One line per linked library and per architecture: "<load command> <install name>"
LINKS="$(/usr/bin/otool -l "$BIN" 2>/dev/null | /usr/bin/awk '
    $1 == "cmd" { cmd = $2 }
    $1 == "name" && cmd ~ /^LC_(LOAD|LOAD_WEAK|REEXPORT|LOAD_UPWARD|LAZY_LOAD)_DYLIB$/ { print cmd, $2 }')"
[ -n "$LINKS" ] || fail "otool listed no linked library for $BIN"

bad=0
for framework in PackageKit CommerceKit StoreFoundation; do
    lines="$(printf '%s\n' "$LINKS" | grep "/PrivateFrameworks/$framework.framework/")"
    if [ -z "$lines" ]; then
        echo "$framework is not linked at all (the check expects it weak-linked)" >&2
        bad=$((bad + 1))
        continue
    fi
    if printf '%s\n' "$lines" | grep -qv '^LC_LOAD_WEAK_DYLIB '; then
        echo "$framework is not weak-linked: $(printf '%s\n' "$lines" | grep -v '^LC_LOAD_WEAK_DYLIB ' | tr '\n' ' ')" >&2
        bad=$((bad + 1))
    fi
done

[ "$bad" -eq 0 ] || fail "$bad of 3 private frameworks are not weak-linked"
pass "PackageKit, CommerceKit and StoreFoundation are weak-linked"
