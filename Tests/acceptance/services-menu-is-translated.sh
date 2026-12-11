#!/bin/bash
# The Services menu entry ("Uninstall with PwareCleaner") must be translated in every
# language of the app. macOS reads its title from ServicesMenu.strings in each .lproj
# folder (developer.apple.com, Services Implementation Guide, "Services Properties").
#
# usage: services-menu-is-translated.sh /path/to/PwareCleaner.app
set -u
. "$(dirname "$0")/lib.sh"
require_app "${1:-}"

TITLE="$(/usr/bin/plutil -extract NSServices.0.NSMenuItem.default raw -o - "$APP/Contents/Info.plist")" \
    || fail "no Services entry in Info.plist"
count=0
for dir in "$APP"/Contents/Resources/*.lproj; do
    lang="$(basename "$dir" .lproj)"
    [ "$lang" != en ] && [ "$lang" != Base ] || continue
    [ -e "$dir/Localizable.strings" ] || continue   # not a language of the app
    value="$(/usr/bin/plutil -extract "$TITLE" raw -o - "$dir/ServicesMenu.strings" 2>/dev/null)"
    [ -n "$value" ] && [ "$value" != "$TITLE" ] || fail "\"$TITLE\" has no translation in $lang"
    count=$((count + 1))
done
[ "$count" -ge 18 ] || fail "only $count languages checked, 18 expected besides English"
pass "\"$TITLE\" is translated in $count languages (fr: $(/usr/bin/plutil -extract "$TITLE" raw -o - "$APP/Contents/Resources/fr.lproj/ServicesMenu.strings"))"
