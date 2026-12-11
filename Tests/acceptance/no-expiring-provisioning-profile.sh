#!/bin/bash
# With a free Apple developer account, a provisioning profile lasts 7 days: an app that
# needs one stops working when it expires. The app needs none if its entitlements are all
# unrestricted on macOS, which holds for an app group whose ID starts with the team ID
# (an iOS-style "group." ID must be authorised by a profile).
#
# usage: no-expiring-provisioning-profile.sh /path/to/PwareCleaner.app
set -u
. "$(dirname "$0")/lib.sh"
require_app "${1:-}"

bad=0
while IFS= read -r profile; do
    echo "provisioning profile embedded: $profile" >&2
    bad=$((bad + 1))
done < <(find "$APP" -name embedded.provisionprofile)

checked=0
while IFS= read -r bundle; do
    raw="$(/usr/bin/codesign -d --entitlements - --xml "$bundle" 2>/dev/null)" || continue
    checked=$((checked + 1))
    team="$(/usr/bin/codesign -dv "$bundle" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    groups="$(printf '%s' "$raw" | /usr/bin/plutil -extract com.apple.security.application-groups xml1 -o - - 2>/dev/null \
        | sed -n 's:.*<string>\(.*\)</string>.*:\1:p')"
    for group in $groups; do
        case "$group" in
            "$team".*) ;;
            *) echo "app group not prefixed by the team ID ($team) in $bundle: $group" >&2; bad=$((bad + 1)) ;;
        esac
    done
done < <(printf '%s\n' "$APP"; find "$APP/Contents" -mindepth 1 \( -name '*.appex' -o -name '*.app' \) 2>/dev/null)

[ "$checked" -ge 1 ] || fail "no signature could be read (run outside a sandboxed shell)"
[ "$bad" -eq 0 ] || fail "$bad item(s) would tie the app to a provisioning profile"
pass "no provisioning profile embedded, every app group starts with the team ID ($checked bundles checked)"
