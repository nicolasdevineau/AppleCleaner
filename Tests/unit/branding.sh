#!/bin/bash
# The app must not use an Apple trademark in its name or an apple in its icon.
# Apple's guidelines for third parties (apple.com/legal/intellectual-property/
# guidelinesfor3rdparties.html, item 3) forbid "an image of a real apple" and any
# variation of an Apple trademark. The app was called AppleCleaner before PwareCleaner.
#
# Allowed: a line that says "former name" (README history, migration of old settings),
# and the address of the GitHub repository, which is not renamed by this change.
#
# usage: Tests/unit/branding.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 2
failed=0

paths="$(git ls-files | grep -i -E 'applecleaner|(^|/)apple\.(svg|png)$')"
if [ -n "$paths" ]; then
    printf 'old name or apple image in a file name:\n%s\n' "$paths"
    failed=$((failed + 1))
fi

lines="$(git ls-files -z | xargs -0 grep -I -n -i 'applecleaner' -- 2>/dev/null \
    | grep -v -i 'former name' \
    | grep -v 'github\.com/nicolasdevineau/AppleCleaner' \
    | grep -v 'repo: "AppleCleaner"' \
    | grep -v '^Tests/unit/branding\.sh:')"
if [ -n "$lines" ]; then
    echo "old name still used ($(printf '%s\n' "$lines" | wc -l | tr -d ' ') lines), first ones:"
    printf '%s\n' "$lines" | head -20
    failed=$((failed + 1))
fi

icons="$(git ls-files | grep -E '\.icon/icon\.json$')"
for icon in $icons; do
    if grep -q -i '"apple' "$icon"; then
        echo "the icon still uses an apple layer: $icon"
        failed=$((failed + 1))
    fi
done

if [ "$failed" -eq 0 ]; then
    echo "PASS: no AppleCleaner name and no apple image left"
else
    echo "FAIL: $failed branding problem(s)"
fi
exit "$failed"
