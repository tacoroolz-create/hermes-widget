#!/usr/bin/env bash
#
# Cut a release: build, stamp the version, make a DMG, sign it for Sparkle and
# regenerate the appcast.
#
#   ./tools_release.sh 1.1          build 1.1 and update dist/appcast.xml
#   ./tools_release.sh 1.1 --notarize   also notarise (needs a Developer ID)
#
# Everything lands in dist/. Upload dist/appcast.xml and dist/Hermes-<v>.dmg to
# wherever Info.plist's SUFeedURL points, keeping the appcast's URL stable.
#
# First time only:
#
#   Vendor/bin/generate_keys
#       Writes an EdDSA private key into your login keychain and prints the
#       public half. Put that in Info.plist under SUPublicEDKey. The private key
#       never leaves the keychain and never belongs in this repo — losing it
#       means no existing install will accept another update, so back it up with
#       `Vendor/bin/generate_keys -x backup.txt` and keep that somewhere safe.
#
#   Set SUFeedURL in Info.plist to the https address the appcast will live at.
#
# Notarisation needs a Developer ID and credentials stored once with:
#   xcrun notarytool store-credentials hermes --apple-id you@example.com \
#       --team-id TEAMID --password <app-specific-password>
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"
VERSION="${1:-}"
NOTARIZE="${2:-}"

if [ -z "$VERSION" ]; then
	echo "usage: ./tools_release.sh <version> [--notarize]" >&2
	exit 1
fi

DIST="$ROOT/dist"
APP="$ROOT/build/HermesWidget.app"
DMG="$DIST/Hermes-$VERSION.dmg"

# ── Version ───────────────────────────────────────────────────────────────────
#
# CFBundleVersion is what Sparkle compares, and it must increase on every
# release. Derived from the marketing version rather than tracked separately:
# one number to remember, and 1.10 still sorts above 1.9 because
# PlistBuddy writes it as the string it is given and Sparkle parses it as a
# version, not a float.
echo "==> version $VERSION"
# Not PlistBuddy: it rewrites the whole file from its parsed form and throws
# away every comment, and Info.plist is where the Sparkle setup is documented.
# This replaces the one <string> that follows the named key and leaves the rest
# of the file byte-identical.
python3 - "$VERSION" <<'PY'
import re, sys
version = sys.argv[1]
path = "Widget/Info.plist"
text = open(path, encoding="utf-8").read()
for key in ("CFBundleShortVersionString", "CFBundleVersion"):
    text, n = re.subn(
        r"(<key>%s</key>\s*\n\s*<string>)[^<]*(</string>)" % key,
        lambda m: m.group(1) + version + m.group(2),
        text, count=1)
    if n != 1:
        raise SystemExit(f"{path}: could not find <key>{key}</key>")
open(path, "w", encoding="utf-8").write(text)
PY

read_plist() {
	/usr/libexec/PlistBuddy -c "Print :$1" Widget/Info.plist 2>/dev/null || true
}
FEED="$(read_plist SUFeedURL)"
PUBKEY="$(read_plist SUPublicEDKey)"
if [ -z "$FEED" ] || [ -z "$PUBKEY" ]; then
	echo
	echo "!! SUFeedURL or SUPublicEDKey is empty in Widget/Info.plist."
	echo "   The DMG will still be built, but nobody can auto-update to it."
	echo "   See the header of this script for the two commands that fix it."
	echo
fi

# ── Build ─────────────────────────────────────────────────────────────────────
./build.sh

if [ "$NOTARIZE" = "--notarize" ]; then
	if ! codesign -dv "$APP" 2>&1 | grep -q "TeamIdentifier=[A-Z0-9]"; then
		echo "!! notarisation needs a Developer ID signature." >&2
		echo "   Set CODESIGN_IDENTITY to it and build again." >&2
		exit 1
	fi
fi

# ── DMG ───────────────────────────────────────────────────────────────────────
echo "==> packaging"
mkdir -p "$DIST"
rm -f "$DMG"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/Hermes.app"
# The drag-to-install target. Without it the DMG is a folder with an app in it
# and people run Hermes from the mounted image, where it cannot update itself.
ln -s /Applications "$STAGE/Applications"

hdiutil create -quiet -volname "Hermes $VERSION" -srcfolder "$STAGE" \
	-ov -format UDZO "$DMG"

if [ "$NOTARIZE" = "--notarize" ]; then
	echo "==> notarising (this takes a few minutes)"
	xcrun notarytool submit "$DMG" --keychain-profile hermes --wait
	# Stapling puts the notarisation ticket inside the DMG, so Gatekeeper
	# clears it without a network round trip on the user's machine.
	xcrun stapler staple "$DMG"
fi

# ── Appcast ───────────────────────────────────────────────────────────────────
if [ -n "$FEED" ] && [ -x Vendor/bin/generate_appcast ]; then
	echo "==> appcast"
	# generate_appcast signs every archive in the directory and writes the XML
	# beside them, reading the private key out of the login keychain.
	Vendor/bin/generate_appcast --download-url-prefix "$(dirname "$FEED")/" "$DIST"
	echo "  $DIST/appcast.xml"
else
	echo "==> appcast skipped (no SUFeedURL, or Vendor/bin/generate_appcast is missing)"
fi

echo
echo "==> $DMG"
du -h "$DMG" | cut -f1
echo
echo "Upload dist/appcast.xml and $(basename "$DMG") to your host, then commit"
echo "the Info.plist version bump."
