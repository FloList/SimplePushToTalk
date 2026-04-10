# Simple Push-To-Talk

`SimplePushToTalk` is a small Bash-based setup for local push-to-talk dictation on Linux.

It is meant to be easy to inspect, easy to run, and easy to modify: one installer script, one generated runtime helper, and local transcription through `whisper.cpp`.

The main goal is to provide an easy, unified dictation workflow across coding agent CLIs such as Claude Code, Codex CLI, and Gemini CLI, so speaking into whichever tool you are using feels consistent.

The project is centered around [`setup-ptt.sh`](./setup-ptt.sh), a one-shot installer that:

- checks or installs required dependencies
- clones and builds `whisper.cpp`
- downloads a Whisper model
- installs a local `ptt-dictate` helper in `~/.local/bin`
- optionally registers a GNOME keyboard shortcut

The installed helper gives you a simple workflow:

1. Press the hotkey once to start recording.
2. Press it again to stop recording.
3. The audio is transcribed locally with `whisper.cpp`.
4. The transcript is copied to your clipboard so you can paste it anywhere.

## Requirements

- Linux
- Bash
- `git`
- `cmake`
- a C++ compiler
- one supported recorder: `arecord`, `parec`, or `pw-record`
- one supported clipboard tool: `wl-copy` or `xclip`

For GNOME shortcut setup, `gsettings` and a GNOME session are required.

## Quick Start

Clone the repository and run the installer:

```bash
git clone <your-repo-url>
cd SimplePushToTalk
chmod +x setup-ptt.sh
./setup-ptt.sh
```

Common options:

```bash
./setup-ptt.sh --language de
./setup-ptt.sh --model small.en
./setup-ptt.sh --hotkey '<Primary><Alt>d'
./setup-ptt.sh --no-hotkey
./setup-ptt.sh --no-install-deps
```

## What Gets Installed

By default, the installer uses:

- Whisper source folder: `~/whisper.cpp`
- Runtime command: `~/.local/bin/ptt-dictate`
- Model: `base.en`
- Language: `en`
- GNOME shortcut: `<Primary><Alt>space`

The generated runtime helper stores temporary state under:

- `${XDG_RUNTIME_DIR:-/tmp}/ptt-dictate-$UID/`

## Usage

After setup:

1. Start your terminal, editor, chat app, or any other text field.
2. Trigger `ptt-dictate` directly or via the configured hotkey.
3. Speak.
4. Trigger it again to stop and transcribe.
5. Paste the copied transcript.

If `~/.local/bin` is not on your `PATH`, call the installed helper with its full path:

```bash
~/.local/bin/ptt-dictate
```

## Scope And Limitations

- This project is primarily aimed at Linux desktop use, especially GNOME.
- Hotkey registration is only automated for GNOME through `gsettings`.
- The helper is intentionally simple: press once to start recording, press again to stop and transcribe.
- `whisper.cpp` is cloned into a directory under your home folder by default rather than being vendored into this repository.
- The runtime helper uses a per-user runtime directory and keeps a `whisper-cli` log when transcription fails.

## Notes

- Transcription is local; it does not require a cloud speech API.
- The script is intended for personal Linux desktops, especially GNOME-based setups.
- The installer supports automatic dependency installation on common package managers: `apt`, `dnf`, `pacman`, and `zypper`.
- If `whisper.cpp` transcription fails, the generated helper now keeps a runtime log so failures are easier to inspect.
- No `.gitignore` is included because the repository itself does not currently produce local build outputs or generated files.

## Repository

This repository is intentionally small. The main entry points are:

- [`setup-ptt.sh`](./setup-ptt.sh)
- [`README.md`](./README.md)
