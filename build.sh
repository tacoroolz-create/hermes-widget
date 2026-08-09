#!/usr/bin/env bash
#
# Build HermesWidget.app.
#
# No Xcode project and no xcodebuild — this is one binary and a folder of
# resources, which swiftc and cp already know how to make. Command Line Tools
# are enough.
#
#   ./build.sh          build into build/HermesWidget.app
#   ./build.sh run      build, then launch it
#
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"
APP="$ROOT/build/HermesWidget.app"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

echo "==> icons"
if python3 -c "import PIL" 2>/dev/null; then
	python3 tools_build_icons.py
else
	echo "  Pillow not installed — reusing the checked-in Widget/Resources"
fi

echo "==> compiling"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Whole-module optimization: it is a handful of files, so the build is fast
# either way, and cross-file inlining is free here.
swiftc -O -wmo \
	-target arm64-apple-macos13.0 \
	-sdk "$SDK" \
	-o "$APP/Contents/MacOS/HermesWidget" \
	Widget/Sources/*.swift

echo "==> bundling"
cp Widget/Info.plist "$APP/Contents/Info.plist"

if [ -d Widget/Resources/AppIcon.iconset ]; then
	iconutil -c icns Widget/Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
fi
cp Widget/Resources/menubar.png Widget/Resources/menubar@2x.png "$APP/Contents/Resources/"

# The web UI, verbatim — the widget loads the same index.html the browser does,
# with ?widget=1. serve.py serves whatever sits next to it, so this directory is
# both the document root and the proxy.
WEB="$APP/Contents/Resources/web"
mkdir -p "$WEB/body_sprites"
cp index.html app.js style.css serve.py "$WEB/"
cp portrait.png "$WEB/"
cp body_sprites/*.png "$WEB/body_sprites/"
rm -f "$WEB/body_sprites/"*.orig.png "$WEB/body_sprites/_source_sheet.png"

# Selectable characters. Both front ends read this same manifest — app.js over
# HTTP, and Sprite.swift straight out of the bundle — so the roster cannot
# disagree between the chat portrait and the desktop sprite.
cp characters.json "$WEB/"
if [ -d characters ]; then
	mkdir -p "$WEB/characters"
	cp -R characters/. "$WEB/characters/"
	# tools_build_char.py's backups are source history, not artwork to ship.
	find "$WEB/characters" -name '*.orig.png' -delete
fi

# Ad-hoc signature. Not distribution signing — it is what lets SMAppService
# register a login item and stops Gatekeeper treating each rebuild as a brand
# new unknown binary.
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 \
	|| echo "  (codesign failed — the app still runs, Launch at Login may not)"

SIZE=$(du -sh "$APP" | cut -f1)
echo "==> built $APP  ($SIZE)"

if [ "${1:-}" = "run" ]; then
	pkill -f HermesWidget.app/Contents/MacOS/HermesWidget 2>/dev/null || true
	open "$APP"
	echo "==> launched — look for her in the menu bar"
fi
