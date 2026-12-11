#!/bin/bash
# Every object of the Xcode project must have its own identifier. Two branches that each add
# a file with a hand-picked identifier can merge into a project where one identifier names two
# files: plutil still accepts it, but Xcode refuses to open the project
# ("... is a member of more than one group").
#
# usage: Tests/unit/project-ids.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
project="$ROOT/PwareCleaner.xcodeproj/project.pbxproj"
duplicates="$(grep -E -o '^[[:space:]]+[0-9A-F]{24} /\*[^*]*\*/ = \{' "$project" \
    | grep -E -o '[0-9A-F]{24}' | sort | uniq -d)"
if [ -n "$duplicates" ]; then
    echo "FAIL: identifiers defined more than once in project.pbxproj:"
    for id in $duplicates; do grep -n "^[[:space:]]*$id " "$project"; done
    exit 1
fi
echo "PASS: every object of project.pbxproj has its own identifier"
