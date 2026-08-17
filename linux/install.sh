#!/bin/bash
# Hermes Widget — Linux installer.
#
# Idempotent: safe to re-run (re-running IS the updater). Installs apt
# packages, a Python venv with vosk, the vosk model, the app files, and
# a launcher. Asks three onboarding questions in the terminal on first run.
#
# Never `curl … | sudo bash`. sudo is asked inside this script, for apt only.
#
# Works in two modes:
#   A. Next to a checkout / extracted archive (make-installer.sh extracts
#      the tarball to a temp dir and runs this from linux/ inside it).
#   B. Piped from curl if the repo is on GitHub — detects standalone and
#      clones to a temp dir first.

set -euo pipefail

# ┌──────────────────────────────────────────────────────────────────────────┐
# │ SET THIS when the repo is pushed to GitHub.                              │
# │                                                                          │
# │ Only the `curl … | bash` path reads it — cloning the repo and running    │
# │ this script from inside it never does, because the files are already     │
# │ there. Leaving it unset breaks the one-line install and nothing else.    │
# └──────────────────────────────────────────────────────────────────────────┘
REPO_URL_DEFAULT="https://github.com/tacoroolz-create/hermes-widget.git"

# ── Source detection ─────────────────────────────────────────────────────────
# This script sits in linux/ inside the repo. The portable half (serve.py,
# app.js, etc.) is one level up. When extracted by make-installer.sh the
# tarball preserves this layout: $tmp/linux/install.sh, $tmp/serve.py.
#
# `${BASH_SOURCE[0]:-}` rather than `${BASH_SOURCE[0]}`: piped through curl
# there is no source file, and `set -u` would abort on the unset element
# before the standalone path below ever gets a chance to run.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" 2>/dev/null && pwd || echo /nonexistent)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"

if [ -f "$REPO_DIR/serve.py" ] && [ -f "$SCRIPT_DIR/hermes.py" ]; then
    # Path A (make-installer.sh or running from a checkout): files are here.
    SOURCE_DIR="$REPO_DIR"
else
    # Path B (piped from curl): clone to a temp dir, then re-exec from there.
    # This only works if the repo is on GitHub and git is available.
    if ! command -v git >/dev/null 2>&1; then
        echo "install.sh cannot find the repo files next to it."
        echo "Expected: $REPO_DIR/serve.py and $SCRIPT_DIR/hermes.py"
        echo ""
        echo "If you piped this script from curl, git is required to clone the repo."
        echo "Install git (apt-get install git) and try again."
        exit 1
    fi

    # A script read from a pipe has no directory to find the rest of the repo
    # in, so it fetches one. The URL is baked in rather than passed as an
    # argument: `curl … | bash` is the whole point of this path, and
    # `curl … | bash -s -- <url>` is not a command anyone pastes correctly.
    # $1 still overrides, for a fork or a branch.
    REPO_URL="${1:-$REPO_URL_DEFAULT}"

    case "$REPO_URL" in
        *tacoroolz-create*|"")
            echo "This copy of install.sh has no repo URL baked into it."
            echo ""
            echo "Whoever packaged this needs to set REPO_URL_DEFAULT at the top"
            echo "of linux/install.sh to the repo's clone URL. Until then, either:"
            echo "  git clone <repo-url> && bash <repo>/linux/install.sh"
            echo "  or: curl -fsSL <install.sh-url> | bash -s -- <repo-url>"
            exit 1
            ;;
    esac

    CLONE_TMP=$(mktemp -d)
    trap 'rm -rf "$CLONE_TMP"' EXIT

    echo "▶ Downloading Hermes from $REPO_URL …"
    if ! git clone --depth 1 "$REPO_URL" "$CLONE_TMP/repo"; then
        echo "Failed to download from $REPO_URL"
        echo "Check the address, and that this machine is online."
        exit 1
    fi

    # Hand off to the copy inside the clone, which will take Path A. Deliberately
    # not `exec`: exec replaces this process and discards the EXIT trap above,
    # which would leave the whole clone sitting in /tmp forever.
    CLONE_EXIT=0
    bash "$CLONE_TMP/repo/linux/install.sh" || CLONE_EXIT=$?
    exit "$CLONE_EXIT"
fi

# ── Install destinations ─────────────────────────────────────────────────────

APP_DIR="$HOME/.local/share/hermes/app"
VENV_DIR="$HOME/.local/share/hermes/venv"
MODELS_DIR="$HOME/.local/share/hermes/models"
CONFIG_DIR="$HOME/.config/hermes"
BIN_DIR="$HOME/.local/bin"
DESKTOP_DIR="$HOME/.local/share/applications"
AUTOSTART_DIR="$HOME/.config/autostart"
ICON_DIR="$HOME/.local/share/icons/hicolor/256x256/apps"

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
    python3-venv python3-pip curl unzip rsync
)

# Optional packages — each tried individually, never fails the whole run.
OPTIONAL_PKGS=(
    "gir1.2-webkit2-4.1"               # WebView (chat window)
    "gir1.2-webkit2-4.0"               # WebView fallback (older API)
    "gir1.2-ayatanaappindicator3-0.1"  # Tray icon (ayatana)
    "gir1.2-appindicator3-0.1"         # Tray icon (legacy)
    "piper"                             # Neural TTS
    "libsecret-tools"                   # secret-tool for key storage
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

# Temporarily disable set -e so a failed apt-get doesn't abort.
set +e
for pkg in "${OPTIONAL_PKGS[@]}"; do
    printf "  trying %-40s … " "$pkg"
    if sudo apt-get install -y "$pkg" >/dev/null 2>&1; then
        echo "installed"
    else
        echo "skipped (not available)"
    fi
done
set -e

echo

# ── 4. Python venv with vosk ─────────────────────────────────────────────────

mkdir -p "$APP_DIR" "$MODELS_DIR" "$CONFIG_DIR" "$BIN_DIR" \
         "$DESKTOP_DIR" "$AUTOSTART_DIR" "$ICON_DIR"

# Idempotent: only create venv if the python binary is missing.
if [ ! -x "$VENV_DIR/bin/python" ]; then
    echo "▶ Creating Python virtual environment …"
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

# The portable half: serve.py, direct_backend.py, claude_backend.py,
# app.js, index.html, style.css, characters.json, portrait.png,
# body_sprites/, characters/, tools_build_*.py, etc.
rsync -a --delete \
    --exclude='linux' --exclude='Widget' --exclude='build' \
    --exclude='Vendor' --exclude='tests' --exclude='.git' \
    --exclude='__pycache__' --exclude='*.pyc' \
    --exclude='.DS_Store' --exclude='.claude' \
    --exclude='*.orig.png' --exclude='_source_sheet.png' \
    "$SOURCE_DIR/" "$APP_DIR/"

# The Linux shell: hermes.py, voice.py, commands.py.
cp "$SCRIPT_DIR/hermes.py" "$SCRIPT_DIR/voice.py" "$SCRIPT_DIR/commands.py" \
   "$APP_DIR/"

# Tray icon — hermes.py looks for web/menubar.png.
mkdir -p "$APP_DIR/web"
if [ -f "$SOURCE_DIR/Widget/Resources/menubar.png" ]; then
    cp "$SOURCE_DIR/Widget/Resources/menubar.png" "$APP_DIR/web/"
fi

# App icon for .desktop and system menu.
if [ -f "$SOURCE_DIR/Widget/Resources/AppIcon.iconset/icon_256x256.png" ]; then
    cp "$SOURCE_DIR/Widget/Resources/AppIcon.iconset/icon_256x256.png" \
       "$ICON_DIR/hermes.png"
elif [ -f "$SOURCE_DIR/portrait.png" ]; then
    # Fallback: use portrait.png as the icon.
    cp "$SOURCE_DIR/portrait.png" "$ICON_DIR/hermes.png"
fi

# ── 8. Launcher script ───────────────────────────────────────────────────────

echo "▶ Writing launcher …"

cat > "$BIN_DIR/hermes" << 'LAUNCHER'
#!/bin/sh
# Hermes Widget launcher.
# Route GTK through XWayland on Wayland sessions (PLAN §2.5).
[ -n "$DISPLAY" ] && export GDK_BACKEND=x11

# Feed the direct-backend settings from config.json into serve.py's env.
# The key rides in the environment, not on the command line (argv is
# world-readable via ps). On macOS this is DirectProvider.environment();
# here we parse config.json with a tiny Python snippet.
CONFIG="$HOME/.config/hermes/config.json"
if [ -f "$CONFIG" ]; then
    eval "$(
        python3 -c '
import json, shlex
try:
    c = json.load(open("'"$CONFIG"'"))
except Exception:
    c = {}
for k, env in [
    ("direct.kind",  "HERMES_DIRECT_KIND"),
    ("direct.url",   "HERMES_DIRECT_URL"),
    ("direct.model", "HERMES_DIRECT_MODEL"),
]:
    v = c.get(k, "")
    if v:
        print(f"export {env}={shlex.quote(str(v))}")
# Key: prefer secret-tool, fall back to the 0600 key file.
import subprocess, os
key = ""
try:
    key = subprocess.check_output(
        ["secret-tool", "lookup", "application", "hermes", "key", "api"],
        stderr=subprocess.DEVNULL).decode().strip()
except Exception:
    pass
if not key:
    kf = os.path.expanduser("~/.config/hermes/direct.key")
    try:
        key = open(kf).read().strip()
    except Exception:
        pass
if key:
    print(f"export HERMES_DIRECT_KEY={shlex.quote(key)}")
' 2>/dev/null
    )"
fi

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

    # Auto-detect Ollama on 127.0.0.1:11434.
    OLLAMA_DETECTED=""
    if curl -sf http://127.0.0.1:11434/api/tags >/dev/null 2>&1; then
        OLLAMA_DETECTED="yes"
        echo "  ★ Ollama detected on localhost:11434!"
        echo "    (choose 3 and press Enter for the default URL)"
    fi

    printf "Choice [1]: "
    read -r backend_choice
    case "$backend_choice" in
        2) BACKEND="claude" ;;
        3) BACKEND="direct" ;;
        *) BACKEND="hermes" ;;
    esac

    # If "direct", ask for the server URL, kind, and key.
    DIRECT_KIND=""
    DIRECT_URL=""
    DIRECT_KEY=""
    DIRECT_MODEL=""
    if [ "$BACKEND" = "direct" ]; then
        echo
        echo "What kind of server?"
        echo "  1. Ollama (local, no key needed)"
        echo "  2. OpenAI-compatible (OpenAI, LM Studio, vLLM, etc.)"
        echo "  3. Anthropic (Claude API)"
        if [ -n "$OLLAMA_DETECTED" ]; then
            printf "Choice [1]: "
        else
            printf "Choice [2]: "
        fi
        read -r kind_choice
        case "$kind_choice" in
            2) DIRECT_KIND="openai" ;;
            3) DIRECT_KIND="anthropic" ;;
            *) DIRECT_KIND="ollama" ;;
        esac

        if [ "$DIRECT_KIND" = "ollama" ]; then
            DIRECT_URL="http://127.0.0.1:11434/v1"
            echo "  Using $DIRECT_URL"
        else
            if [ "$DIRECT_KIND" = "anthropic" ]; then
                default_url="https://api.anthropic.com"
            else
                default_url=""
            fi
            printf "Server URL [%s]: " "$default_url"
            read -r DIRECT_URL
            DIRECT_URL="${DIRECT_URL:-$default_url}"
        fi

        # Ask for a model name.
        if [ "$DIRECT_KIND" = "ollama" ]; then
            # Try to list available models from the Ollama API.
            ollama_models=""
            if [ -n "$OLLAMA_DETECTED" ]; then
                ollama_models="$(curl -sf http://127.0.0.1:11434/api/tags 2>/dev/null \
                    | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    for m in d.get("models", []):
        print(m.get("name", ""))
except Exception:
    pass
' 2>/dev/null)"
            fi
            if [ -n "$ollama_models" ]; then
                echo "Available models:"
                echo "$ollama_models" | head -10 | sed 's/^/  /'
                printf "Model name (pick one above or type): "
            else
                printf "Model name (e.g. llama3.2): "
            fi
            read -r DIRECT_MODEL
        elif [ "$DIRECT_KIND" = "anthropic" ]; then
            printf "Model name (e.g. claude-sonnet-4-20250514): "
            read -r DIRECT_MODEL
        else
            printf "Model name (e.g. gpt-4o): "
            read -r DIRECT_MODEL
        fi

        # Ask for API key (not needed for ollama).
        if [ "$DIRECT_KIND" != "ollama" ]; then
            printf "API key: "
            read -r DIRECT_KEY
        fi
    fi

    # Question 3: may she listen?
    echo
    printf 'May she listen for "Hey Hermes"? [y/N]: '
    read -r voice_choice
    case "$voice_choice" in
        y|Y|yes) VOICE_ENABLED="true" ;;
        *) VOICE_ENABLED="false" ;;
    esac

    # Write config.json using Python for valid JSON (avoids fragile
    # shell heredoc + comma splicing).
    DIRECT_KIND_VAL="$DIRECT_KIND" \
    DIRECT_URL_VAL="$DIRECT_URL" \
    DIRECT_MODEL_VAL="$DIRECT_MODEL" \
    CHARACTER_VAL="$CHARACTER" \
    BACKEND_VAL="$BACKEND" \
    VOICE_VAL="$VOICE_ENABLED" \
    python3 << 'PYEOF'
import json, os

cfg = {
    "character":       os.environ["CHARACTER_VAL"],
    "backend":         os.environ["BACKEND_VAL"],
    "voice.enabled":   os.environ["VOICE_VAL"] == "true",
    "voice.duckMedia": True,
    "voice.earcons":   True,
    "spriteScale":     0.75,
}

kind  = os.environ.get("DIRECT_KIND_VAL", "")
url   = os.environ.get("DIRECT_URL_VAL", "")
model = os.environ.get("DIRECT_MODEL_VAL", "")
if kind:
    cfg["direct.kind"]  = kind
if url:
    cfg["direct.url"]   = url
if model:
    cfg["direct.model"] = model

cfg_path = os.path.expanduser("~/.config/hermes/config.json")
os.makedirs(os.path.dirname(cfg_path), exist_ok=True)
with open(cfg_path, "w") as f:
    json.dump(cfg, f, indent=4)
    f.write("\n")
os.chmod(cfg_path, 0o600)
PYEOF

    chmod 600 "$CONFIG_FILE"

    # Store the key with secret-tool if available, else a 0600 file.
    if [ -n "$DIRECT_KEY" ]; then
        if command -v secret-tool >/dev/null 2>&1; then
            printf "%s" "$DIRECT_KEY" | secret-tool store \
                --label "Hermes Widget API key" \
                application hermes key api 2>/dev/null || true
            echo "  Key stored in the system keyring (secret-tool)."
        else
            # Fall back to a 0600 file only the launcher reads.
            KEY_FILE="$CONFIG_DIR/direct.key"
            printf "%s" "$DIRECT_KEY" > "$KEY_FILE"
            chmod 600 "$KEY_FILE"
            echo "  Key stored in $KEY_FILE (chmod 600)."
            echo "  Install libsecret-tools for keyring integration."
        fi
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