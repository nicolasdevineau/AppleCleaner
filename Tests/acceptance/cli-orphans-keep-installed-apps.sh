#!/bin/bash
# `pwarecleaner list-orphaned` must not report files that belong to an installed app.
# Regression check for the search that ran with an empty list of installed apps and
# reported the files of almost every installed app as orphans.
#
# Read-only: it only lists. It never calls `remove-orphaned`.
#
# usage: cli-orphans-keep-installed-apps.sh /path/to/PwareCleaner.app
set -u
. "$(dirname "$0")/lib.sh"
require_app "${1:-}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

run_with_timeout 300 "$WORK/out.txt" "$BIN" list-orphaned
code=$?
[ "$code" -eq 0 ] || fail "list-orphaned exited with $code (124 = still running after 300 s)"
grep -q '^Found [0-9][0-9]* orphaned files\.$' "$WORK/out.txt" || fail "no final count line in the output"

# Bundle identifiers of the apps installed in the standard folders.
: > "$WORK/ids.txt"
for dir in /Applications /Applications/Utilities "$HOME/Applications"; do
    [ -d "$dir" ] || continue
    for plist in "$dir"/*.app/Contents/Info.plist; do
        [ -f "$plist" ] || continue
        id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null)"
        [ -n "$id" ] && echo "$id" >> "$WORK/ids.txt"
    done
done
sort -u "$WORK/ids.txt" -o "$WORK/ids.txt"
count="$(wc -l < "$WORK/ids.txt" | tr -d ' ')"
[ "$count" -gt 0 ] || fail "no installed app found to compare with"

# An orphan whose name is exactly "<bundle id>" or "<bundle id>.<something>" belongs to
# an installed app (com.example.App, com.example.App.plist, com.example.App.savedState…).
: > "$WORK/hits.txt"
grep '^/' "$WORK/out.txt" | while IFS= read -r path; do
    name="$(basename "$path" | tr '[:upper:]' '[:lower:]')"
    while IFS= read -r id; do
        lower="$(echo "$id" | tr '[:upper:]' '[:lower:]')"
        case "$name" in
            "$lower"|"$lower".*) echo "$id  <-  $path" >> "$WORK/hits.txt" ;;
        esac
    done < "$WORK/ids.txt"
done

if [ -s "$WORK/hits.txt" ]; then
    apps="$(cut -d' ' -f1 "$WORK/hits.txt" | sort -u | wc -l | tr -d ' ')"
    cat "$WORK/hits.txt" >&2
    fail "files of $apps installed app(s) out of $count are listed as orphans"
fi
pass "no file of the $count installed apps is listed as orphan ($(grep -c '^/' "$WORK/out.txt") orphans listed)"
