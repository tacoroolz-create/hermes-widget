#!/bin/bash
# Hermes Widget — Linux installer.
#
# Idempotent: safe to re-run (re-running IS the updater). Installs apt
# packages, a Python venv with vosk, the vosk model, the app files, and
# a launcher. Asks three onboarding questions in the terminal on first run.
#
# Never `curl … | sudo bash`. sudo is asked inside this script, for apt only.

set -euo pipefail

# Where the repo / extracted archive lives. If this script is next to a
# checkout, that's the source; otherwise we were downloaded standalone.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"

# If install.sh sits next to linux/ and serve.py, it's a checkout.
if [ -f "$SCRIPT_DIR/commands.py" ] && [ -f "$REPO_DIR/serve.py" ]; then
    SOURCE_DIR="$REPO_DIR"
elif [ -f "$SCRIPT_DIR/../serve.py" ]; then
    SOURCE_DIR="$REPO_DIR"
else
    echo "install.sh cannot find serve.py next to it."
    echo "Make sure you're running this from the repo or the extracted archive."
    exit 1
fi

# Install destinations.
APP_DIR="$HOME/.local/share/hermes/app"
VENV_DIR="$HOME/.local/share/hermes/venv"
MODELS_DIR="$HOME/.local/share/hermes/models"
CONFIG_DIR="$HOME/.config/hermes"
BIN_DIR="$HOME/.local/bin"
DESKTOP_DIR="$HOME/.local/share/applications"
AUTOSTART_DIR="$HOME/.config/autostart"

VOSK_MODEL_URL="https://alphacephei.com/vosk/models/vosk-model-small-en-us-0.15.zip"
VOSK_MODEL_DIR="$MODELS_DIR/vosk-model-small-en-us-0.15"

# ── 1. Refuse if apt-get is missing ─────────────────────────────────────────

if ! command -v apt-get >/dev/null 2>&1; then
    echo "This installer expects apt-get (Debian/Ubuntu/Voyager)."
    echo "Your system doesn't have it — install the equivalent packages manually."
    exit 1
fi

# ── 2. apt packages — one password prompt, announced ─────────────────────────

REQUIRED_PKGS=(
    python3-gi python3-gi-cairo gir1.2-gtk-3.0
    pulseaudio-utils
    espeak-ng
    playerctl
    mpv
    python3-venv python3-pip curl
)

OPTIONAL_PKGS=(
    "gir1.2-webkit2-4.1"          # WebView (chat window)
    "gir1.2-ayatanaappindicator3-0.1"  # Tray icon (ayatana)
    "gir1.2-appindicator3-0.1"    # Tray icon (legacy)
    "piper"                        # Neural TTS
)

echo "╔══════════════════════════════════════════════════╗"
echo "║        Hermes Widget — Linux Installer          ║"
echo "╚══════════════════════════════════════════════════╝"
echo
echo "I need to install system packages with apt."
echo "You will be asked for your password once, now."
echo

sudo apt-get update -qq
sudo apt-get install -y "${REQUIRED_PKGS[@]}"

# ── 3. Optional packages — install individually, never fail the whole run ────

for pkg in "${OPTIONAL_PKGS[@]}"; do
    echo "  trying $pkg …"
    sudo apt-get install -y "$pkg" 2>/dev/null || \
        echo "    (skipped: $pkg not available)"
done

# ── 4. Python venv with vosk ─────────────────────────────────────────────────

echo "▶ Creating Python virtual environment …"
mkdir -p "$APP_DIR" "$VENV_DIR" "$MODELS_DIR" "$CONFIG_DIR"

if [ ! -d "$VENV_DIR" ] || [ ! -f "$VENV_DIR/bin/python" ]; then
    python3 -m venv "$VENV_DIR"
fi

echo "▶ Installing vosk …"
"$VENV_DIR/bin/pip" install --quiet vosk

# ── 5. Vosk model — download + unzip (~40 MB) ────────────────────────────────

if [ ! -d "$VOSK_MODEL_DIR" ]; then
    echo "▶ Downloading Vosk model (~40 MB) …"
    tmp_zip="$(mktemp)"
    curl -L --progress-bar -o "$tmp_zip" "$VOSK_MODEL_URL"
    unzip -q -o "$tmp_zip" -d "$MODELS_DIR"
    rm -f "$tmp_zip"
    echo "  Model installed at $VOSK_MODEL_DIR"
else
    echo "▶ Vosk model already present, skipping."
fi

# ── 6. Piper — best effort ───────────────────────────────────────────────────

if ! command -v piper >/dev/null 2>&1; then
    echo "▶ Piper (neural TTS) not found — espeak-ng will be used instead."
    echo "  To add piper later, see https://github.com/rhasspy/piper"
else
    echo "▶ Piper found."
fi

# ── 7. Copy the app files ────────────────────────────────────────────────────

echo "▶ Installing application files …"

# The portable half: serve.py, app.js, index.html, style.css, characters.json,
# body_sprites/, characters/, portrait.png, tools_build_char.py, etc.
rsync -a --delete \
    --exclude='linux' --exclude='Widget' --exclude='build' \
    --exclude='tests' --exclude='.git' --exclude='__pycache__' \
    "$SOURCE_DIR/" "$APP_DIR/"

# The Linux shell: hermes.py, voice.py, commands.py.
cp "$SCRIPT_DIR/hermes.py" "$SCRIPT_DIR/voice.py" "$SCRIPT_DIR/commands.py" \
   "$APP_DIR/"

# ── 8. Launcher script ───────────────────────────────────────────────────────

echo "▶ Writing launcher …"
mkdir -p "$BIN_DIR"
cat > "$BIN_DIR/hermes" << 'LAUNCHER'
#!/bin/sh
# Hermes Widget launcher.
# Route GTK through XWayland on Wayland sessions (§2.5).
[ -n "$DISPLAY" ] && export GDK_BACKEND=x11
exec ~/.local/share/hermes/venv/bin/python \
    ~/.local/share/hermes/app/hermes.py "$@"
LAUNCHER
chmod +x "$BIN_DIR/hermes"

# Warn if ~/.local/bin is not on PATH.
case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *)
        echo
        echo "⚠  $BIN_DIR is not on your PATH."
        echo "   Add this line to ~/.bashrc or ~/.profile:"
        echo '   export PATH="$HOME/.local/bin:$PATH"'
        echo
        ;;
esac

# ── 9. .desktop files ────────────────────────────────────────────────────────

echo "▶ Writing .desktop files …"
mkdir -p "$DESKTOP_DIR" "$AUTOSTART_DIR"

cat > "$DESKTOP_DIR/hermes.desktop" << EOF
[Desktop Entry]
Type=Application
Name=Hermes Widget
Comment=Desktop pet with voice and chat
Exec=$BIN_DIR/hermes
Icon=hermes
Terminal=false
Categories=Utility;Accessibility;
EOF

# Autostart copy (same file).
cp "$DESKTOP_DIR/hermes.desktop" "$AUTOSTART_DIR/hermes.desktop"

# ── 10. Onboarding — three questions in the terminal ─────────────────────────

CONFIG_FILE="$CONFIG_DIR/config.json"

if [ ! -f "$CONFIG_FILE" ]; then
    echo
    echo "╔══════════════════════════════════════════════════╗"
    echo "║              First-run Setup                    ║"
    echo "╚══════════════════════════════════════════════════╝"
    echo

    # Question 1: which character?
    echo "Which character would you like?"
    echo "  1. Hermes (default)"
    echo "  2. Vera"
    echo "  3. Pip"
    echo "  4. Mubaba"
    printf "Choice [1]: "
    read -r char_choice
    case "$char_choice" in
        2) CHARACTER="vera" ;;
        3) CHARACTER="pip" ;;
        4) CHARACTER="mubaba" ;;
        *) CHARACTER="hermes" ;;
    esac

    # Question 2: which model backend?
    echo
    echo "Which model backend would you like?"
    echo "  1. Hermes Agent (default — uses your Hermes config)"
    echo "  2. Claude Code"
    echo "  3. My Own Model (OpenAI-compatible server)"

    # Auto-detect Ollama.
    if curl -sf http://127.0.0.1:11434/api/tags >/dev/null 2>&1; then
        echo "  ★ Ollama detected on localhost:11434!"
        echo "    (My Own Model with http://127.0.0.1:11434/v1)"
    fi

    printf "Choice [1]: "
    read -r backend_choice
    case "$backend_choice" in
        2) BACKEND="claude" ;;
        3) BACKEND="direct" ;;
        *) BACKEND="hermes" ;;
    esac

    # If "direct", ask for the server URL and key.
    DIRECT_URL=""
    DIRECT_KEY=""
    if [ "$BACKEND" = "direct" ]; then
        printf "Server URL [http://127.0.0.1:11434/v1]: "
        read -r DIRECT_URL
        DIRECT_URL="${DIRECT_URL:-http://127.0.0.1:11434/v1}"
        printf "API key (optional, press Enter to skip): "
        read -r DIRECT_KEY
    fi

    # Question 3: may she listen?
    echo
    printf "May she listen for \"Hey Hermes\"? [y/N]: "
    read -r voice_choice
    case "$voice_choice" in
        y|Y|yes) VOICE_ENABLED="true" ;;
        *) VOICE_ENABLED="false" ;;
    esac

    # Write config.json.
    cat > "$CONFIG_FILE" << EOF
{
    "character": "$CHARACTER",
    "backend": "$BACKEND",
    "voice.enabled": $VOICE_ENABLED,
    "voice.duckMedia": true,
    "voice.earcons": true,
    "spriteScale": 0.75
EOF

    if [ -n "$DIRECT_URL" ]; then
        echo "    ," >> "$CONFIG_FILE"
        echo "    \"direct.url\": \"$DIRECT_URL\"" >> "$CONFIG_FILE"
        if [ -n "$DIRECT_KEY" ]; then
            echo "    ,\"direct.key\": \"$DIRECT_KEY\"" >> "$CONFIG_FILE"
        fi
    fi

    echo "}" >> "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE"

    # Store key with secret-tool if available, else the 0600 file already has it.
    if [ -n "$DIRECT_KEY" ] && command -v secret-tool >/dev/null 2>&1; then
        echo "$DIRECT_KEY" | secret-tool store \
            --label "Hermes Widget API key" \
            application hermes key api 2>/dev/null || true
    fi

    echo
    echo "✓ Configuration saved to $CONFIG_FILE"
fi

# ── 11. Launch ───────────────────────────────────────────────────────────────

echo
echo "▶ Launching Hermes …"
echo "  The tray icon should appear in your system tray."
echo "  If it doesn't, run: $BIN_DIR/hermes"
echo

# Launch in the background — don't block the terminal.
nohup "$BIN_DIR/hermes" >/dev/null 2>&1 &

echo "✓ Done! Hermes is running."