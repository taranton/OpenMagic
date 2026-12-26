# OpenMagic

**English** · [Українська](README.uk.md)

[![tests](https://github.com/taranton/OpenMagic/actions/workflows/tests.yml/badge.svg)](https://github.com/taranton/OpenMagic/actions/workflows/tests.yml)

**Right-click a file on your Mac, say what you want, and it gets done.**

## [⬇ Download OpenMagic for Mac](https://github.com/taranton/OpenMagic/releases/latest/download/OpenMagic.dmg)

**Українською:** [завантажити для Mac](https://github.com/taranton/OpenMagic/releases/latest/download/OpenMagic.dmg) · [як встановити](README.uk.md)

New to GitHub? You don't need an account, and you can ignore the list of files above. Just do this:

1. **[Download the app](https://github.com/taranton/OpenMagic/releases/latest/download/OpenMagic.dmg)** and open the downloaded file.
2. Drag **OpenMagic** onto the **Applications** folder.
3. Open OpenMagic from Applications. If macOS asks whether to open an app from the internet, click **Open**. A star
   appears at the top of the screen.
4. Click the star, open **Settings** and connect an AI. If you have a ChatGPT plan, just sign in. If not, a
   [free Google key](#a-free-key-from-google) takes a couple of minutes.
5. Right-click any file → **Services → OpenMagic**, and write what you want.

You need macOS 14 or newer. The app is signed and checked by Apple.

https://github.com/user-attachments/assets/e2782437-337f-4b0a-a813-8430028eef68

The other day I had to send a video, and it was too big. My new Mac had nothing that could shrink it. It is always
something like that: a PDF that should be a Word file, a long recording to cut, two clips to join. Each time you look
for another app, or upload your file to some website.

So I made one app where you just ask:

> "Make this video smaller than 100 MB"
>
> "Merge these two PDFs, the contract first"
>
> "Turn these photos into JPG and put them in a new folder"

OpenMagic looks at your files, picks the right tools, runs them and checks the result. You don't need to know any
commands. It is free, and the code is open.

## Is it safe?

This was the part I cared about most.

- **Your originals stay.** New files appear next to the old ones.
- **It asks before anything risky.** If it wants to delete, replace or move something, it stops and tells you in plain
  words which files and what will happen. Even after your yes, the old version goes to the Trash.
- **Your Mac holds the leash.** The tools run in a locked box made by macOS: they can't touch your other files,
  go online or read your passwords, unless you allow that one step.

I didn't want to just hope this works, so there are more than a hundred automatic [tests](Tests). Many of them try to do
something bad on purpose: delete a file, go online, read a password. The app has to ask first or stop it.

![OpenMagic asks before it deletes a file](docs/question.png)

It is still an early version, and AI makes mistakes. Keep copies of important files and look at the result.

You can also select files and press **⌃⌥M**, or click the star. It is built for Apple silicon and Intel, but I have
hardly tested it on Intel yet, so tell me how it goes. Older versions are in [Releases](../../releases).

## Which AI does the work?

You choose:

- **One on your own Mac**, with [Ollama](https://ollama.com) or [LM Studio](https://lmstudio.ai). Free, and nothing
  leaves your computer.
- **Your ChatGPT plan.** Just sign in.
- **A key** from OpenAI, Anthropic, Google Gemini, OpenRouter and other services. Google gives one for free, see below.

With an AI from the internet, your request, the file names and whatever it reads to do the job go to that company.
OpenMagic itself has no account, no ads and no tracking.

### A free key from Google

All you need is a Google account.

1. Open [Google AI Studio](https://aistudio.google.com/apikey), sign in and click **Create API key**. Copy the key.
2. In OpenMagic open **Settings → Gemini**, paste the key and click **Save**.
3. Under **Model** choose one with **Flash** in its name, then click **Check connection**.

The free key has a daily limit. Google may use what you send with it to improve its products, and people there may read
it, so don't use it for private documents. For apps used in the EU, the UK and Switzerland, Google's
[terms](https://ai.google.dev/gemini-api/terms) ask for a paid key.

<details>
<summary>Addresses and settings</summary>

| | What to enter |
|---|---|
| Ollama | `http://localhost:11434/v1`. Raise the context size to at least 16k, the default is too short |
| LM Studio | `http://localhost:1234/v1`, with a model loaded and a context of at least 16k |
| Your own server or another service | its OpenAI-compatible address, and a key if it wants one |
| Your own server behind Cloudflare Access or another gate | its `https` address, and the names and values the gate asks for under **Additional headers** |

The model must be able to use tools. **Check connection** in Settings tries it and tells you. Small models (about 4B)
manage simple jobs, bigger ones make fewer mistakes. Keys and headers are kept in the macOS Keychain.

![Settings](docs/settings.png)

</details>

## Good to know

- Pictures, PDF, archives and simple video jobs work right away. MP3, GIF, joining videos and an exact size need
  `ffmpeg`. If you have Homebrew, the app offers to install it.
- The app speaks English and Ukrainian. You can write to it in any language your AI knows.

<details>
<summary>How the protection works, and its limits</summary>

Two layers, and neither depends on the AI behaving well:

1. **Before each command** the app reads it and works out what it would do. Deleting, replacing, moving, going online,
   installing, controlling other apps, or anything it does not recognise needs your yes.
2. **While it runs**, macOS holds the command in a sandbox. Files that were there before are locked, new ones can only
   appear next to the files you picked, there is no internet, and passwords, keys, mail and browser data can't be read.
   Your yes opens only what you were asked about.

The AI can be fooled by text hidden in a file, so the app doesn't count on it to resist. A helper script it wants to keep
for later tasks is shown to you in full first. In History, every task has a log of the exact commands that were run and
the scripts that were written. It stays on your Mac and is deleted together with the history entry.

If a copy can't be put in the Trash first, nothing is changed. Text inside your files can't approve a step, only the
buttons can.

The limits: installing software and changing Mac settings run without the sandbox once you agree, one plain command at
a time. Python packages come from PyPI without a question, into the app's own folder, ready-made ones only and without
sight of your files. The sandbox uses `sandbox-exec`, which Apple calls deprecated though macOS still relies on it.

Found a way around it? Please report it privately first.

</details>

## Build it yourself

You need Xcode 16 or newer.

```bash
Scripts/build.sh
```

```bash
Scripts/test.sh
```

The tests need no AI and no internet. To make a signed disk image with your own Developer ID and a saved `notarytool`
profile:

```bash
SIGN_ID="Developer ID Application: …" NOTARY_PROFILE=name Scripts/release.sh
```

## Tell me what broke

Bug reports and ideas are welcome in [Issues](../../issues). The most useful ones say what you asked for, which AI you
used and what happened.

Licence: MIT. The programs OpenMagic can use are listed in [THIRD_PARTY.md](THIRD_PARTY.md).
