# Installing Hermes on Linux

> **⚠️ NOT READY TO SEND YET.** The voice assistant is written but not yet
> connected — see [FINISH.md](FINISH.md). Delete this box once that work lands,
> then hand this page to whoever is installing.

A small character who lives on your desktop. You can type to her, or talk to her.

This guide assumes **Voyager 26.04** (or any Ubuntu-based Linux). You do not need
to know anything about Linux to follow it. Every command is one line — copy it,
paste it, press Enter.

---

## What you need first

- The file **`hermes-linux-installer.sh`** (whoever sent you here will have sent
  it too — save it to your **Downloads** folder)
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

Click into the terminal window, then paste this and press **Enter**:

```bash
bash ~/Downloads/hermes-linux-installer.sh
```

> **Pasting into a terminal needs Ctrl+Shift+V, not Ctrl+V.** Right-click →
> Paste works too. This trips up almost everyone the first time.

That's the whole installation. Everything below is just telling you what you'll
see so nothing surprises you.

---

## Step 3 — What happens next

The installer talks to you as it goes. In order:

**1. It asks for your password.**

```
I need to install system packages with apt.
You will be asked for your password once, now.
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

## If something goes wrong

**Nothing appeared, or the terminal showed red text.**
Run this and send the person who helped you the last 20 lines:

```bash
hermes
```

That starts her from the terminal so you can see what she's complaining about.

**"command not found: hermes"**
Close the terminal, open a new one, try again. If it still says that:

```bash
export PATH="$HOME/.local/bin:$PATH" && hermes
```

**She can't hear me.**
Check the microphone is the one she's listening to: click her icon in the bar →
**Voice** → **Input Device**, and pick the right one.

**She talks over my music.**
That's a setting — her menu icon → **Voice** → **Voice Settings**.

**I want her gone.**

```bash
rm -rf ~/.local/share/hermes ~/.config/hermes ~/.local/bin/hermes ~/.config/autostart/hermes.desktop ~/.local/share/applications/hermes.desktop
```

That removes her completely. Your chat history and reading files stay in
`~/HermesReading` — delete that folder too if you want nothing left.

**To update her later**, run the installer again. It's safe to re-run as many
times as you like; it keeps your settings and just refreshes her.

---

## For whoever is sending this

### Making the installer file

From a checkout, on any machine with bash:

```bash
./linux/make-installer.sh
```

That produces `linux/hermes-linux-installer.sh` — one self-contained file with
the whole app inside it. Send it however you like: email, Drive, Dropbox, a USB
stick. Nothing needs hosting and nothing needs a GitHub account.

The file is around 30 MB, which is over Gmail's 25 MB attachment limit — Gmail
will offer to send it via Drive automatically, or use a link.

### The one-line curl install

This repo has no GitHub remote, so there is no URL to curl yet. If you push it,
`install.sh` already handles being piped, and the one-liner becomes:

```bash
curl -fsSL https://raw.githubusercontent.com/USER/REPO/main/linux/install.sh | bash
```

Substitute your own `USER/REPO`. Note it is **not** `curl … | sudo bash` — the
script asks for sudo itself, for the package-install step only, so a compromised
URL can't silently take root.

### What the installer touches

Nothing outside the user's own home folder, apart from apt packages:

```
~/.local/share/hermes/     the app, the Python environment, the voice model
~/.config/hermes/          settings, and the API key if one was entered
~/.local/bin/hermes        the launcher
~/.config/autostart/       so she starts at login
~/HermesReading/           reading files, alarms, saved radio stations
```

API keys go into the system keyring via `secret-tool` when it's available, and a
`0600` file when it isn't.
