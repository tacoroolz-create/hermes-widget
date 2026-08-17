# Installing Hermes on Linux

A small character who lives on your desktop. You can type to her, or talk to her.

This guide assumes **Voyager 26.04** (or any Ubuntu-based Linux). You do not need
to know anything about Linux to follow it. Every command is one line — copy it,
paste it, press Enter.

> **Worth knowing before you start.** The Linux version is new and has not been
> run on a real Linux machine yet — it was built on a Mac. It may well need a fix
> or two on first run. That is what [TROUBLESHOOTING.md](TROUBLESHOOTING.md) is
> for: point a coding assistant at it and it has everything needed to diagnose
> and repair this. Nothing here can damage your computer — everything installs
> inside your own home folder and uninstalls with one line.

---

## What you need first

- An internet connection
- Your computer's password — you'll be asked for it once
- About **10 minutes**, most of it waiting for downloads

---

## Step 1 — Open the terminal

Press **Ctrl + Alt + T**.

A black window with text in it will open. That's the terminal. It's just a place
to type commands — you can't break anything by opening it.

*(If Ctrl+Alt+T does nothing: click the menu button in the corner of the screen,
type `terminal` into the search box, and click the Terminal icon.)*

---

## Step 2 — Paste this one line

Click into the terminal window, then paste this whole line and press **Enter**:

```bash
sudo apt update && sudo apt install -y git && git clone https://github.com/tacoroolz-create/hermes-widget.git ~/hermes && bash ~/hermes/linux/install.sh
```

> **Pasting into a terminal needs Ctrl+Shift+V, not Ctrl+V.** Right-click →
> Paste works too. This trips up almost everyone the first time.

That's the whole installation. Everything below just tells you what you'll see,
so nothing surprises you.

This puts a copy of Hermes' source code in a folder called **`hermes`** in your
home folder. Leave it there — that's what a coding assistant will need if
anything has to be fixed, and it's how you update her later.

---

## Step 3 — What happens next

The installer talks to you as it goes. In order:

**1. It asks for your password.**

```
[sudo] password for yourname:
```

Type your normal login password and press Enter.

**The letters won't appear as you type — not even dots.** That's deliberate, not
a broken keyboard. Type it and press Enter.

**2. It downloads things.** A few minutes. You'll see progress bars. The biggest
is a 40 MB file that lets her hear you without sending your voice to anyone —
all the listening happens on your own computer.

**3. It asks you three questions.**

- **Which character?** Four choices. Press **1** and Enter if you don't care —
  you can change her later.
- **Which brain should she use?** If you already have something called Ollama
  running, it finds it and says so — pick that. Otherwise pick the option the
  person who sent you this told you to.
- **May she listen?** Say yes if you want to talk to her rather than type.

**4. She appears.** Bottom-right of your screen, plus a small icon in the bar at
the top or bottom of your screen.

---

## How to tell it worked

- There's a character standing in the bottom-right corner of your screen
- There's a small Hermes icon in your top or bottom bar — **click it for the
  menu**, that's where everything lives
- Click the character herself to open the chat window

She starts automatically every time you log in from now on. You don't have to do
any of this again.

**If any of those three things didn't happen**, jump to
[TROUBLESHOOTING.md](TROUBLESHOOTING.md) — or hand that file to a coding
assistant along with what you saw.

---

## Talking to her

Say **"Hey Hermes"**, wait a beat, then say what you want.

Ordinary questions just work — *"Hey Hermes, what's the weather like?"*

Some things she does herself instead of asking her brain:

| Say this | She does this |
|---|---|
| "Hey Hermes, pause the music" | Pauses Spotify, YouTube, whatever's playing |
| "Hey Hermes, next track" | Skips a song |
| "Hey Hermes, what's playing?" | Tells you the song |
| "Hey Hermes, play jazz radio" | Finds an internet radio station |
| "Hey Hermes, set a timer for 10 minutes" | Sets it, and tells you the time back |
| "Hey Hermes, remind me at 5 to call mum" | Says it out loud at 5 |
| "Hey Hermes, be quiet" | Stops her talking |
| "Hey Hermes, go quiet" | Hides her (get her back from the menu icon) |

To have her read you a text file, put the file in the **HermesReading** folder in
your home folder, then say *"Hey Hermes, read me"* and the file's name. She
remembers where you got to.

---

## Updating her later

```bash
cd ~/hermes && git pull && bash linux/install.sh
```

Safe to run as often as you like. It keeps your settings and just refreshes her.

---

## Getting rid of her

```bash
rm -rf ~/.local/share/hermes ~/.config/hermes ~/.local/bin/hermes ~/.config/autostart/hermes.desktop ~/.local/share/applications/hermes.desktop
```

That removes her completely. Your reading files and saved radio stations stay in
`~/HermesReading`, and the source code stays in `~/hermes` — delete those two
folders as well if you want nothing left.

---

## Quick fixes

**Nothing appeared, or the terminal showed red text.**
Run this — it starts her in the terminal so you can see what she's complaining
about, and the output is exactly what a coding assistant needs:

```bash
hermes
```

**"command not found: hermes"**
Close the terminal, open a new one, try again. If it still says that:

```bash
export PATH="$HOME/.local/bin:$PATH" && hermes
```

**She can't hear me.**
Click her icon in the bar → **Voice** → **Input Device**, and pick the right
microphone.

**She talks over my music.**
Her menu icon → **Voice** → **Voice Settings**.

**There's no icon in the bar.**
Some desktops hide it. She still works — click her directly to open the chat.
See [TROUBLESHOOTING.md](TROUBLESHOOTING.md) §4.

Anything else: [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

---

## For whoever is sending this

Replace `tacoroolz-create/hermes-widget` in the command above with your fork, and set
`REPO_URL_DEFAULT` at the top of [install.sh](install.sh) to match — that second
one is only read by the `curl` one-liner below, not by the clone command.

### Why clone rather than `curl … | bash`

The one-liner also works, once `REPO_URL_DEFAULT` is set:

```bash
curl -fsSL https://raw.githubusercontent.com/tacoroolz-create/hermes-widget/main/linux/install.sh | bash
```

But it clones to a temp directory and deletes it afterwards, leaving no source on
the machine. Since this port still needs field-fixing, the recipient wants the
checkout — so the clone command is the one to send.

Note it is **not** `curl … | sudo bash`. The script asks for sudo itself, for the
package-install step only, so a compromised URL can't silently take root.

### Offline or no-GitHub option

`./linux/make-installer.sh` produces a single self-contained
`hermes-linux-installer.sh` (~34 MB) with the whole app inside it, for a USB
stick or a machine that can't reach GitHub. Same installer, no checkout left
behind.

### What the installer touches

Nothing outside the user's own home folder, apart from apt packages:

```
~/hermes/                  the source checkout (from the clone command)
~/.local/share/hermes/     the app, the Python environment, the voice model
~/.config/hermes/          settings, and the API key if one was entered
~/.local/bin/hermes        the launcher
~/.config/autostart/       so she starts at login
~/HermesReading/           reading files, alarms, saved radio stations
```

API keys go into the system keyring via `secret-tool` when it's available, and a
`0600` file when it isn't.
