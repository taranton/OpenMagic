# OpenMagic

Right-click files in Finder, say what you want in your own words, and an AI assistant does it on your Mac.

> "Compress this video to under 100 MB" · "Merge these PDFs, the contract first" · "Convert these photos to JPG in a new folder"

- **Several steps, not one command.** It looks at the files, picks a way, does it, checks the result and tells you.
- **Your model.** A local one through Ollama, LM Studio or any OpenAI-compatible server, or OpenAI, Anthropic, Google Gemini with your own key, or your ChatGPT plan.
- **Asks in plain language.** Before anything is deleted, replaced, moved or installed you see which files and what happens to them.
- **Small.** A native menu-bar app under 5 MB, with no bundled browser, no account and no tracking.

![A video on its way under 100 MB, and the result](docs/task.png)

The app speaks English and Ukrainian: Ukrainian on a Mac set to Ukrainian, English on any other, or as you choose in
Settings → General. You can write your request in any language the model knows.

Status: early version. Keep backups of important files.

## Install

Download the `.dmg` from [Releases](../../releases), open it and drag OpenMagic to Applications. It is signed and
checked by Apple. macOS 14 or newer, Apple silicon or Intel (Intel has had little testing so far).

A short introduction opens the first time. After that the app lives in the menu bar as a star; connect a model as described below.

## Open it

1. Select files in Finder, right-click → **Services → OpenMagic**; or
2. press **⌃⌥M** (you can change it) with files selected; or
3. click the star in the menu bar.

For 2 and 3 macOS asks once whether the app may talk to Finder. That is how it learns what is selected.

## Set up a model

Open Settings from the gear in the panel or by right-clicking the menu-bar icon.

![The settings window](docs/settings.png)

| Connection | What you need |
|---|---|
| Ollama | `http://localhost:11434/v1`. Raise its context size to at least 16k: the default is too short for this |
| LM Studio | `http://localhost:1234/v1`, with a model loaded and a context of at least 16k |
| Own server, or OpenRouter, Groq, Mistral, DeepSeek and other services with an OpenAI-compatible address | its address, and a key if it wants one |
| OpenAI, Anthropic, Gemini | your key, kept in the macOS Keychain |
| ChatGPT plan | sign in on OpenAI's page |

The model has to be able to *use tools*. **Check connection** tries it and says so. A 4B model manages simple
jobs; bigger ones make fewer mistakes.

With a model on your Mac nothing leaves it. With any other, your request, the file names and what the
assistant reads to do the task go to that provider.

## How your files are protected

![The app asks before it deletes a file](docs/question.png)

Two layers that do not depend on the model behaving well:

1. **Before each command** the app reads it and works out what it would do. Deleting, replacing, moving,
   changing, using the internet, installing, controlling other apps, or anything it does not recognise needs your yes.
2. **While it runs** macOS itself holds the command inside a sandbox: files that existed before are locked, new
   ones can only appear next to the files you picked, there is no internet, and passwords, keys, mail and
   browser data cannot be read. Your yes opens only what you were asked about.

After a yes, the earlier version of a file goes to the **Trash**; if no copy can be made first, nothing is changed. File names and contents are treated as data:
nothing written in them can approve a step. Only the buttons can.

**Limits.** Installing software and changing Mac settings run without the sandbox once you agree, and then only as one
plain command by itself. Python packages an assistant needs are fetched from PyPI without a question, into the app's own
folder, ready-made ones only and without sight of your files. The sandbox uses
`sandbox-exec`, which Apple calls deprecated though macOS still relies on it. A mistake inside a *new* file is
still a mistake: look at the result. Found a way around? Please report it privately first.

**Without extra programs** pictures, PDF (also into Word, as text), archives and simple video jobs work with what macOS has. MP3, GIF,
joining videos and a finer choice of size need `ffmpeg`; the app offers to install it through Homebrew if you have that.

## Build and test

Xcode 16 or newer, macOS 14 or newer:

```bash
Scripts/build.sh
```

```bash
Scripts/test.sh
```

A signed disk image for other people's Macs, with your own Developer ID and a saved `notarytool` profile:

```bash
SIGN_ID="Developer ID Application: …" NOTARY_PROFILE=name Scripts/release.sh
```

The tests need no model and no internet. They cover the command check, the sandbox with real commands on throwaway
files, the message formats of all providers, the sign-in, the settings and the question card.

## Licence

MIT. See [THIRD_PARTY.md](THIRD_PARTY.md) for the programs it can use.
