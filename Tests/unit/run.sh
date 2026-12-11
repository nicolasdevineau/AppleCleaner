#!/bin/bash
# Compiles and runs the unit test programs with swiftc (no Xcode project needed).
# They exercise the sources of the app and of the root helper directly, in scratch folders,
# without privileges.
#
# usage: Tests/unit/run.sh [lipo|helper|deeplink|orphans|services|migration|localization|sentinel-swift6|branding|project]...   (default: all)
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
[ "$#" -gt 0 ] || set -- lipo helper deeplink orphans services migration localization sentinel-swift6 branding project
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
                "$ROOT/PwareCleaner/Logic/Lipo.swift" \
                "$ROOT/Tests/unit/Support/TestSupport.swift" \
                "$ROOT/Tests/unit/LipoTests/main.swift"
            ;;
        helper)
            build_and_run HelperTests \
                "$ROOT/PwareCleaner/Logic/Lipo.swift" \
                "$ROOT/PwareCleanerHelper/HelperPolicy.swift" \
                "$ROOT/PwareCleanerHelper/SecureFileOps.swift" \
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
                "$ROOT/PwareCleaner/Logic/OrphanMatching.swift" \
                "$ROOT/Tests/unit/Support/TestSupport.swift" \
                "$ROOT/Tests/unit/OrphanMatchingTests/main.swift"
            ;;
        services)
            build_and_run OrphanedServicesTests \
                "$ROOT/PwareCleaner/Logic/OrphanedServices.swift" \
                "$ROOT/Tests/unit/Support/TestSupport.swift" \
                "$ROOT/Tests/unit/OrphanedServicesTests/main.swift"
            ;;
        migration)
            build_and_run FormerNameMigrationTests \
                "$ROOT/PwareCleaner/Logic/FormerNameMigration.swift" \
                "$ROOT/Tests/unit/Support/TestSupport.swift" \
                "$ROOT/Tests/unit/FormerNameMigrationTests/main.swift"
            ;;
        localization)
            build_and_run LocalizationTests \
                "$ROOT/Tests/unit/Support/TestSupport.swift" \
                "$ROOT/Tests/unit/LocalizationTests/main.swift"
            ;;
        branding)
            echo "== Branding (no Apple trademark in the name or the icon)"
            "$ROOT/Tests/unit/branding.sh" || failed=$((failed + 1))
            ;;
        project)
            echo "== Xcode project identifiers"
            "$ROOT/Tests/unit/project-ids.sh" || failed=$((failed + 1))
            ;;
        sentinel-swift6)
            # Not a test program: Sentinel must compile in the Swift 6 language mode, where
            # data races between threads are compile errors.
            echo "== Sentinel in Swift 6 language mode"
            if swiftc -swift-version 6 -typecheck \
                "$ROOT/PwareCleanerSentinel/main.swift" \
                "$ROOT/PwareCleanerSentinel/FileWatcher.swift" \
                "$ROOT/Shared/DeepLinkURL.swift" 2>"$OUT/sentinel-swift6.log"; then
                grep -E 'warning:' "$OUT/sentinel-swift6.log"
                echo "PASS: Sentinel compiles in Swift 6 language mode"
            else
                cat "$OUT/sentinel-swift6.log"
                echo "FAIL: Sentinel does not compile in Swift 6 language mode"
                failed=$((failed + 1))
            fi
            ;;
        *) echo "unknown suite: $suite" >&2; exit 2 ;;
    esac
done
echo
if [ "$failed" -eq 0 ]; then echo "All unit suites passed."; else echo "$failed unit suite(s) failed."; fi
exit "$failed"
