#!/bin/bash
# Hermes Widget — self-extracting installer builder.
#
# Produces a single hermes-linux-installer.sh (~5 MB, mostly sprite PNGs)
# that the friend can run with:
#
#   bash ~/Downloads/hermes-linux-installer.sh
#
# The script tars the portable half + linux/ directory, appends it base64'd
# to a stub script that extracts and runs install.sh.
#
# Path A (self-extracting) works today with no hosting.
# Path B (curl piped) works if the repo is pushed to GitHub — install.sh
# detects which mode it's in by whether it sits next to a checkout.

set -euo pipefail

# macOS bsdtar embeds Apple Double (._*) and .DS_Store metadata by default.
# These are useless on Linux and bloat the installer by ~30%. Suppress them.
export COPYFILE_DISABLE=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"

# Verify we're sitting next to a checkout.
if [ ! -f "$REPO_DIR/serve.py" ] || [ ! -f "$SCRIPT_DIR/install.sh" ]; then
    echo "make-installer.sh must be run from the repo's linux/ directory."
    echo "Expected: $REPO_DIR/serve.py and $SCRIPT_DIR/install.sh"
    exit 1
fi

OUTPUT="${1:-$REPO_DIR/linux/hermes-linux-installer.sh}"
TMP_TAR="$(mktemp)"
TMP_PAYLOAD="$(mktemp)"

trap 'rm -f "$TMP_TAR" "$TMP_PAYLOAD"' EXIT

echo "▶ Tarring the portable half + linux/ …"

# The portable half: everything except the Swift app, build artifacts,
# tests, and git. Plus the linux/ directory with all scripts.
# Apple metadata (._*, .DS_Store) is excluded — it bloats the tarball
# and serves no purpose on Linux.
tar czf "$TMP_TAR" \
    -C "$REPO_DIR" \
    --exclude='._*' \
    --exclude='.DS_Store' \
    --exclude='build' \
    --exclude='tests' \
    --exclude='.git' \
    --exclude='__pycache__' \
    --exclude='*.pyc' \
    --exclude='*.orig.png' \
    --exclude='_source_sheet.png' \
    --exclude='linux/hermes-linux-installer.sh' \
    --exclude='linux/make-installer.sh' \
    serve.py direct_backend.py claude_backend.py \
    app.js index.html style.css characters.json portrait.png \
    tools_build_char.py \
    body_sprites/ characters/ \
    Widget/Resources/menubar.png \
    Widget/Resources/AppIcon.iconset/icon_256x256.png \
    linux/

echo "▶ Base64-encoding payload …"
base64 < "$TMP_TAR" > "$TMP_PAYLOAD"
PAYLOAD_SIZE=$(wc -c < "$TMP_PAYLOAD")
TAR_SIZE=$(wc -c < "$TMP_TAR")
echo "  Archive: $(( TAR_SIZE / 1024 )) KB, encoded: $(( PAYLOAD_SIZE / 1024 )) KB"

echo "▶ Writing stub script …"

cat > "$OUTPUT" << 'STUB'
#!/bin/bash
# Hermes Widget — self-extracting Linux installer.
#
# Usage: bash hermes-linux-installer.sh
#
# This file contains a base64'd tar archive appended after the __PAYLOAD__
# marker. It extracts itself to a temp directory and runs install.sh.

set -euo pipefail

echo "╔══════════════════════════════════════════════════╗"
echo "║   Hermes Widget — Self-extracting Installer     ║"
echo "╚══════════════════════════════════════════════════╝"
echo

# Find the payload line.
PAYLOAD_LINE=$(awk '/^__PAYLOAD__$/{print NR + 1; exit}' "$0")

if [ -z "$PAYLOAD_LINE" ]; then
    echo "Error: could not find payload marker in this file."
    echo "The file may be corrupted — re-download it."
    exit 1
fi

# Extract to a temp directory.
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

echo "▶ Extracting …"
tail -n +"$PAYLOAD_LINE" "$0" | base64 -d | tar xz -C "$TMP_DIR"

# Run install.sh from the extracted linux/ directory.
# `|| INSTALL_EXIT=$?` rather than checking $? on the next line: `set -e` kills
# this script the moment install.sh returns non-zero, so a bare call would make
# everything below unreachable in exactly the case it is written for.
echo "▶ Running installer …"
INSTALL_EXIT=0
bash "$TMP_DIR/linux/install.sh" "$@" || INSTALL_EXIT=$?
if [ "$INSTALL_EXIT" -ne 0 ]; then
    echo "Installer exited with code $INSTALL_EXIT."
    echo "The extracted files are in: $TMP_DIR"
    echo "(they will be cleaned up when you press Enter)"
    read -r _
fi
exit "$INSTALL_EXIT"

__PAYLOAD__
STUB

# Append the base64'd payload.
cat "$TMP_PAYLOAD" >> "$OUTPUT"

chmod +x "$OUTPUT"

OUTPUT_SIZE=$(wc -c < "$OUTPUT")
echo
echo "✓ Created: $OUTPUT"
echo "  Size: $(( OUTPUT_SIZE / 1024 / 1024 )) MB ($OUTPUT_SIZE bytes)"
echo
echo "  Send this file to your friend. They run:"
echo "    bash ~/Downloads/hermes-linux-installer.sh"