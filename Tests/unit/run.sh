#!/bin/bash
# Compiles and runs the unit test programs with swiftc (no Xcode project needed).
# They exercise the sources of the app and of the root helper directly, in scratch folders,
# without privileges.
#
# usage: Tests/unit/run.sh [lipo|helper|deeplink|orphans]...   (default: all)
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
[ "$#" -gt 0 ] || set -- lipo helper deeplink orphans
failed=0

build_and_run() {
    local name="$1"
    shift
    echo "== $name"
    if ! swiftc -swift-version 5 -o "$OUT/$name" "$@" 2>"$OUT/$name.log"; then
        cat "$OUT/$name.log"
        echo "FAIL: $name does not compile"
        failed=$((failed + 1))
        return
    fi
    grep -E 'warning:' "$OUT/$name.log"
    "$OUT/$name" || failed=$((failed + 1))
}

for suite in "$@"; do
    case "$suite" in
        lipo)
            build_and_run LipoTests \
                "$ROOT/AppleCleaner/Logic/Lipo.swift" \
                "$ROOT/Tests/unit/Support/TestSupport.swift" \
                "$ROOT/Tests/unit/LipoTests/main.swift"
            ;;
        helper)
            build_and_run HelperTests \
                "$ROOT/AppleCleaner/Logic/Lipo.swift" \
                "$ROOT/AppleCleanerHelper/HelperPolicy.swift" \
                "$ROOT/AppleCleanerHelper/SecureFileOps.swift" \
                "$ROOT/Tests/unit/Support/TestSupport.swift" \
                "$ROOT/Tests/unit/HelperTests/main.swift"
            ;;
        deeplink)
            build_and_run DeepLinkTests \
                "$ROOT/Shared/DeepLinkURL.swift" \
                "$ROOT/Tests/unit/Support/TestSupport.swift" \
                "$ROOT/Tests/unit/DeepLinkTests/main.swift"
            ;;
        orphans)
            build_and_run OrphanMatchingTests \
                "$ROOT/AppleCleaner/Logic/OrphanMatching.swift" \
                "$ROOT/Tests/unit/Support/TestSupport.swift" \
                "$ROOT/Tests/unit/OrphanMatchingTests/main.swift"
            ;;
        *) echo "unknown suite: $suite" >&2; exit 2 ;;
    esac
done
echo
if [ "$failed" -eq 0 ]; then echo "All unit suites passed."; else echo "$failed unit suite(s) failed."; fi
exit "$failed"
