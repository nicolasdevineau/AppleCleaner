#!/bin/bash
# The app must not use an Apple trademark in its name or an apple in its icon.
# Apple's guidelines for third parties (apple.com/legal/intellectual-property/
# guidelinesfor3rdparties.html, item 3) forbid "an image of a real apple" and any
# variation of an Apple trademark. The app was called AppleCleaner before PwareCleaner.
#
# Allowed: a line that says "former name" (README history, migration of old settings).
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
    | grep -v '^Tests/unit/branding\.sh:')"
if [ -n "$lines" ]; then
    echo "old name still used ($(printf '%s\n' "$lines" | wc -l | tr -d ' ') lines), first ones:"
    printf '%s\n' "$lines" | head -20
    failed=$((failed + 1))
fi

# Pearcleaner, the original app, is named only to credit it: the license, the credits, the
# history of its releases and the notice at the top of each modified file. Anywhere else (a
# text shown in the app, a file name, a log file, a skip list) the app is PwareCleaner.
# Misspellings found in translations (Pearlcleaner, Pearcleaer) count too.
pear="$(git ls-files -z -- . ':!LICENSE.md' ':!Builds/changes.md' ':!announcements.json' \
        ':!PwareCleaner/announcements.json' ':!Packages/AlinFoundation/VENDORED.md' ':!Tests/unit/branding.sh' \
    | xargs -0 grep -I -n -i -E 'pearl?cleae?r?|alienator88' -- 2>/dev/null \
    | grep -v 'Modified in the PwareCleaner fork of Pearcleaner' \
    | grep -v -E 'github\.com/(alienator88|sponsors/alienator88)' \
    | grep -v -E '^(README\.md|\.github/ISSUE_TEMPLATE/config\.yml|FUNDING\.yml):')"
if [ -n "$pear" ]; then
    echo "original app's name used outside the credits ($(printf '%s\n' "$pear" | wc -l | tr -d ' ') lines):"
    printf '%s\n' "$pear" | cut -c1-160 | head -20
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
    echo "PASS: no AppleCleaner name, no apple image, Pearcleaner named only in the credits"
else
    echo "FAIL: $failed branding problem(s)"
fi
exit "$failed"
