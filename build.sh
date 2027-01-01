#!/usr/bin/env bash
#
# Build VeraCity.app.
#
# No Xcode project and no xcodebuild — this is one binary and a folder of
# resources, which swiftc and cp already know how to make. Command Line Tools
# are enough.
#
#   ./build.sh          build into build/VeraCity.app
#   ./build.sh run      build, then launch it
#
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"
APP="$ROOT/build/VeraCity.app"
EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' Widget/Info.plist)"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

echo "==> icons"
if python3 -c "import PIL" 2>/dev/null; then
	python3 tools_build_icons.py
else
	echo "  Pillow not installed — reusing the checked-in Widget/Resources"
fi

# ── Sparkle ───────────────────────────────────────────────────────────────────
#
# The updater. Fetched rather than committed: it is 15MB of framework that one
# curl reproduces exactly from a tagged release, and it changes about twice a
# year. Delete Vendor/ to re-fetch.
SPARKLE_VERSION="2.9.5"
SPARKLE="$ROOT/Vendor/Sparkle.framework"
if [ ! -d "$SPARKLE" ]; then
	echo "==> fetching Sparkle $SPARKLE_VERSION"
	mkdir -p "$ROOT/Vendor"
	if curl -fsSL -o "$ROOT/Vendor/sparkle.tar.xz" \
		"https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
	then
		tar xf "$ROOT/Vendor/sparkle.tar.xz" -C "$ROOT/Vendor"
		rm -f "$ROOT/Vendor/sparkle.tar.xz"
		rm -rf "$ROOT/Vendor/Sparkle Test App.app" "$ROOT/Vendor/Symbols"
	else
		echo "  download failed — building without the updater."
	fi
fi

echo "==> compiling"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Whole-module optimization: it is a handful of files, so the build is fast
# either way, and cross-file inlining is free here.
# Sparkle is optional at compile time. `-D HAS_SPARKLE` is what Updater.swift
# switches on, so a build with no Vendor/ still produces a working app — one
# whose "Check for Updates…" says the build has no updater in it.
SPARKLE_FLAGS=()
if [ -d "$SPARKLE" ]; then
	SPARKLE_FLAGS=(-D HAS_SPARKLE -F "$ROOT/Vendor" -framework Sparkle
		-Xlinker -rpath -Xlinker "@executable_path/../Frameworks")
fi

swiftc -O -wmo \
	-target arm64-apple-macos15.0 \
	-sdk "$SDK" \
	-framework RealityKit \
	-framework CoreML \
	-framework AppKit \
	"${SPARKLE_FLAGS[@]}" \
	-o "$APP/Contents/MacOS/$EXECUTABLE" \
	Widget/Sources/*.swift
# The display rename and the native filename must agree or LaunchServices says
# "executable is missing" even after a perfectly successful swiftc run.
test -x "$APP/Contents/MacOS/$EXECUTABLE"

echo "==> bundling"
cp Widget/Info.plist "$APP/Contents/Info.plist"

# Sparkle rides in Contents/Frameworks, which is where the rpath above points.
# -R preserves the framework's symlink layout; a flattened copy fails to load.
if [ -d "$SPARKLE" ]; then
	mkdir -p "$APP/Contents/Frameworks"
	cp -R "$SPARKLE" "$APP/Contents/Frameworks/"
fi

if [ -d Widget/Resources/AppIcon.iconset ]; then
	iconutil -c icns Widget/Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
fi
cp Widget/Resources/menubar.png Widget/Resources/menubar@2x.png "$APP/Contents/Resources/"

# Preprocess CelShading.metal with RealityKit SDK headers inlined so runtime
# MTLDevice.makeLibrary(source:) compiles cleanly on CLT-only Macs.
if [ -f Widget/Sources/CelShading.metal ]; then
	echo "==> bundling CelShading.metal"
	python3 - "$SDK/System/Library/Frameworks/RealityKit.framework/Headers" \
		Widget/Sources/CelShading.metal \
		"$APP/Contents/Resources/CelShading.metal" <<'METAL_PY'
import os, re, sys
hdr_dir, src_path, dst_path = sys.argv[1], sys.argv[2], sys.argv[3]
seen = set()
pat = re.compile(r'#(?:include|import)\s+(?:<RealityKit/([^>]+)>|"([^"]+)")')
def inline(fname):
    if fname in seen:
        return ""
    seen.add(fname)
    txt = open(os.path.join(hdr_dir, fname)).read()
    return pat.sub(lambda m: inline(m.group(1) or m.group(2)), txt)
body = open(src_path).read()
out = pat.sub(lambda m: inline(m.group(1) or m.group(2)), body)
open(dst_path, "w").write(out)
METAL_PY
fi

# Vera City garden, stages, characters, outfits, and skeleton-only animations.
# Optimized once into build/opt-cache (opaque textures downscaled to 1024px JPEG
# with 64-byte USDZ alignment, alpha PNGs untouched, no duplicate USDZ copies).
VERA_CITY="$APP/Contents/Resources/vera-city"
mkdir -p "$VERA_CITY"
if [ -d assets/vera-city ] && python3 -c "import PIL" 2>/dev/null && [ -f tools_optimize_usdz.py ]; then
	echo "==> bundling & optimizing Vera City assets"
	python3 tools_optimize_usdz.py assets/vera-city "$VERA_CITY" "$ROOT/build/opt-cache"
elif [ -d assets/vera-city ]; then
	echo "==> bundling Vera City assets (unoptimized fallback)"
	cp -R assets/vera-city/. "$VERA_CITY/"
	find "$VERA_CITY" -name '.gitkeep' -delete
fi

# OpenANI-1 Core ML gesture models (fp32, compiled via MLModel.compileModel
# so Command Line Tools builds work without full Xcode / coremlcompiler).
OPENANI_SRC=""
if [ -d "assets/vera-city/openani" ]; then
	OPENANI_SRC="assets/vera-city/openani"
elif [ -d "$HOME/openani-coreml-check" ]; then
	OPENANI_SRC="$HOME/openani-coreml-check"
fi
if [ -n "$OPENANI_SRC" ] && [ -d "$OPENANI_SRC/body_greater_rewritten_trace_fp32.mlpackage" ] && [ -d "$OPENANI_SRC/decoder_trace_fp32.mlpackage" ]; then
	echo "==> bundling OpenANI-1 Core ML models"
	OPENANI_CACHE="$ROOT/build/openani-cache"
	OPENANI_OUT="$APP/Contents/Resources/OpenANI"
	mkdir -p "$OPENANI_CACHE" "$OPENANI_OUT"
	for pair in "body:body_greater_rewritten_trace_fp32.mlpackage" "decoder:decoder_trace_fp32.mlpackage"; do
		NAME="${pair%%:*}"
		PKG="$OPENANI_SRC/${pair#*:}"
		CACHED="$OPENANI_CACHE/$NAME.mlmodelc"
		if [ ! -d "$CACHED" ] || [ "$PKG/Manifest.json" -nt "$CACHED" ]; then
			echo "  compiling $NAME.mlmodelc (fp32)"
			swift -e '
import Foundation
import CoreML
let src = URL(fileURLWithPath: CommandLine.arguments[1])
let dst = URL(fileURLWithPath: CommandLine.arguments[2])
let compiled = try MLModel.compileModel(at: src)
try? FileManager.default.removeItem(at: dst)
try FileManager.default.copyItem(at: compiled, to: dst)
try? FileManager.default.removeItem(at: compiled)
' "$PKG" "$CACHED"
		fi
		cp -R "$CACHED" "$OPENANI_OUT/$NAME.mlmodelc"
	done
	for data_file in body.json mel.f32; do
		if [ -f "$OPENANI_SRC/$data_file" ]; then
			cp "$OPENANI_SRC/$data_file" "$OPENANI_OUT/$data_file"
		fi
	done
fi

# The web UI, verbatim — the widget loads the same index.html the browser does,
# with ?widget=1. serve.py serves whatever sits next to it, so this directory is
# both the document root and the proxy.
WEB="$APP/Contents/Resources/web"
mkdir -p "$WEB/body_sprites"
# direct_backend.py, keyring_file.py and memory_extractor.py are imported by
# serve.py at module scope — leaving one out stops the proxy dead on import.
# The extractor is stateless; the Swift app owns the actual memory database.
cp index.html app.js style.css spotify_player.html spotify_player.js \
    serve.py direct_backend.py keyring_file.py memory_extractor.py "$WEB/"
# The character builder ships too — "New Character from Image…" runs this exact
# script, so the app can make a character without a checkout to run it from.
cp tools_build_char.py "$WEB/"
# Anything serve.py imports at module scope has to be beside it in the bundle
# or in the stdlib. Miss one and the proxy dies on import, which the app shows
# as a blank chat window and nothing else — so fail the build instead.
/usr/bin/python3 - "$WEB" <<'PY'
import ast, importlib.util, pathlib, sys
web = pathlib.Path(sys.argv[1])
tree = ast.parse((web / "serve.py").read_text())
names = set()
for node in tree.body:                      # module scope only — a guarded
    if isinstance(node, ast.Import):        # import inside a function is the
        names |= {a.name.split(".")[0] for a in node.names}   # caller's problem
    elif isinstance(node, ast.ImportFrom) and node.module and not node.level:
        names.add(node.module.split(".")[0])
missing = [n for n in sorted(names)
           if not (web / f"{n}.py").exists() and importlib.util.find_spec(n) is None]
if missing:
    sys.exit("serve.py imports are missing from the bundle: " + ", ".join(missing))
PY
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

# ── Signing ───────────────────────────────────────────────────────────────────
#
# The identity decides whether the microphone permission survives a rebuild.
# TCC remembers a grant against the code signature, and an ad-hoc signature has
# no identity — its requirement is the cdhash, which changes with every byte of
# the binary, so every build looks like a brand new app and the prompt returns.
#
# In preference order:
#   $CODESIGN_IDENTITY   — whatever you set, normally a Developer ID
#   "Hermes Widget Dev"  — the local self-signed identity, ./tools_signing_setup.sh
#   ad-hoc               — works, but re-prompts for permissions on every build
echo "==> signing"
if [ -n "${CODESIGN_IDENTITY:-}" ]; then
	SIGN_ID="$CODESIGN_IDENTITY"
elif security find-identity -v -p codesigning 2>/dev/null | grep -qF "Hermes Widget Dev"; then
	SIGN_ID="Hermes Widget Dev"
else
	SIGN_ID="-"
fi

# Nested code is signed first and separately: the outer seal covers the
# framework's signature, so signing the app first and the framework second
# invalidates the app. Sparkle's XPC services are nested inside the framework
# and are signed the same way, deepest first.
if [ -d "$APP/Contents/Frameworks/Sparkle.framework" ]; then
	find "$APP/Contents/Frameworks/Sparkle.framework" \
		\( -name "*.xpc" -o -name "*.app" \) -print0 2>/dev/null |
		while IFS= read -r -d '' nested; do
			codesign --force --sign "$SIGN_ID" --timestamp=none \
				--options runtime "$nested" >/dev/null 2>&1 || true
		done
	codesign --force --sign "$SIGN_ID" --timestamp=none --options runtime \
		"$APP/Contents/Frameworks/Sparkle.framework" >/dev/null 2>&1 || true
fi

# Keep the renamed entitlement file explicit. A stale path must fail the build,
# not silently become an unsigned permission configuration after the fallback.
ENTITLEMENTS="Widget/VeraAgent.entitlements"
if [ ! -f "$ENTITLEMENTS" ]; then
	echo "!! missing entitlements file: $ENTITLEMENTS" >&2
	exit 1
fi

if codesign --force --sign "$SIGN_ID" --timestamp=none \
		--options runtime --entitlements "$ENTITLEMENTS" \
		"$APP" 2>/dev/null; then
	if [ "$SIGN_ID" = "-" ]; then
		echo "  ad-hoc — macOS will re-ask for the microphone after every build."
		echo "  Run ./tools_signing_setup.sh once to stop that."
	else
		echo "  signed as \"$SIGN_ID\""
	fi
else
	# Hardened runtime is optional for local development; entitlements are not.
	# Never drop audio-input in the fallback permission configuration.
	codesign --force --sign "$SIGN_ID" --timestamp=none \
		--entitlements "$ENTITLEMENTS" "$APP" >/dev/null 2>&1 \
		&& echo "  signed as \"$SIGN_ID\" (without hardened runtime, entitlements kept)" \
		|| { echo "!! codesign failed" >&2; exit 1; }
fi

SIZE=$(du -sh "$APP" | cut -f1)
echo "==> built $APP  ($SIZE)"

if [ "${1:-}" = "run" ]; then
	pkill -f "$APP/Contents/MacOS/$EXECUTABLE" 2>/dev/null || true
	open "$APP"
	echo "==> launched — look for her in the menu bar"
fi
