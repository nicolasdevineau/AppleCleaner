#!/bin/bash
# Runs every acceptance check against a built app and reports each result.
# usage: run-all.sh /path/to/PwareCleaner.app   (a Release build, for the entitlement check)
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
[ -n "${1:-}" ] || { echo "usage: $0 /path/to/PwareCleaner.app" >&2; exit 2; }
failed=0
for check in \
    cli-orphans-keep-installed-apps.sh \
    cli-uninstall-runs.sh \
    cli-output-has-no-diagnostics.sh \
    release-has-no-debug-entitlement.sh \
    private-frameworks-are-weak-linked.sh \
    no-expiring-provisioning-profile.sh \
    askpass-refuses-direct-call.sh \
    services-menu-is-translated.sh
do
    echo "== $check"
    "$DIR/$check" "$1" || failed=$((failed + 1))
done
echo
if [ "$failed" -eq 0 ]; then echo "All checks passed."; else echo "$failed check(s) failed."; fi
exit "$failed"
