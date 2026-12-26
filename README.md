# qwenzy

Your own private Qwen chatbot on a rented Hetzner server, which you talk to from your PC or your phone, by text
or by voice. The server is created when you start a session and deleted when you stop, so you only pay for the
hours you use (~€0.47/hour). Your chats stay on your PC.

- **Model:** Qwen4-35B-A3B, abliterated, Q4_K_M ([satellitedown/Qwen4-35B-A3B-Abliterated-GGUF](https://huggingface.co/satellitedown/Qwen4-35B-A3B-Abliterated-GGUF)), on Ollama.
  It runs CPU-only on a Hetzner CCX43 (16 vCPU, 64 GB). Replies come at ~20–25 tokens/s, depending on the host
  Hetzner gives you. Another model can be set with `QWENZY_MODEL` (see Settings).
- **Phone page:** an HTTPS page served by the session's server. Voice goes in through Whisper and comes back
  through Kokoro (English) or Piper (Norwegian). Hands-free talk works while the screen is on.
- **Encrypted disk:** a Hetzner volume that stays between sessions. It holds the phone's chats and a copy of the
  model, so the model is only downloaded once.

## What you need

- **A Hetzner Cloud account and an API key with Read & Write access.** In the console: your project → Security →
  API tokens. Use a project of its own for qwenzy, because the server is given this key so the phone can end a
  session.
- **Python 3.11 or newer, and OpenSSH.** This is standard on Linux and macOS. On Windows, use WSL.
- **For voice in the terminal:** Linux with PipeWire (`pw-record`, `pw-play`; standard on current Fedora and
  Ubuntu). The `stt-test`/`tts-test` tools need it too. Without it, you type in the terminal and use the phone page
  for voice, which works from any phone or browser.
- **A Hetzner account allowed a 16-vCPU dedicated server.** New accounts start with limits. If `start` says the
  limit is exceeded, ask Hetzner for a higher one (the Limits page in the Cloud Console, or a support request).

Nothing else: the commands call Hetzner's API directly.

## Install

```bash
git clone https://github.com/mikaelra/qwenzy.git
cd qwenzy
./install.sh          # links the commands into ~/.local/bin, asks for your API key, makes an SSH key
```

## Use

```bash
qwen-session start notes   # create the server and open the chat "notes" (first time ~10 min, later faster)
qwen-session stop          # save the phone's chats, lock the disk, delete the server
```

When the server is up, `start` shows a QR code. Scan it with your phone. Once the phone is in, you can switch the
PC off: the **End** button on the phone deletes the server.

With the [iPhone app](ios/README.md) you can also start and stop the server from the phone, without the PC: run
`qwen-web phone-setup` once and scan its QR in the app.

| Command | What it does |
|---|---|
| `qwen-session setup` | Save or replace your API key, make an SSH key |
| `qwen-session start [chat]` | Create the server, install the phone page, show its QR code, open the chat |
| `qwen-session chat [chat]` | Open a chat on the running server |
| `qwen-session web` | Show the phone link and QR code again |
| `qwen-session status` | Show whether a server is running, for how long, and the cost so far |
| `qwen-session stop [--force]` | Save the phone's chats, lock the disk and delete the server (`--force` skips saving if the server can't be reached) |
| `qwen-chat [chat]` / `qwen-chat -l` | Chat in the terminal, by typing or by voice (Enter on an empty line records from the mic; `/voice`, `/en`, `/no`) / list chats |
| `qwen-local setup` / `start [chat]` / `stop` | Run it all on your own PC instead (see below) |
| `qwen-web link --new` | Make a new phone link; the phone using the old one is logged out |
| `qwen-web phone-setup` | QR for the iPhone app, so it can start and stop the server itself (needs `qrencode`) |
| `qwen-web sync <chat>` / `--all` | Sync chats between the PC and the server by hand |
| `stt-test record` / `run [--no]` | Compare speech-to-text models on your own voice (`--no` = Norwegian, with NB-Whisper) |
| `tts-test ask [--no] "..."` | Hear Qwen answer aloud with each voice (`--no` = Norwegian) |

## Run it on your own PC instead

If your PC has the memory for it, the model and the voice can run there instead, with no Hetzner and no cost per
hour. `qwen-local` uses the same voice app as the server (speech recognition, the voices, the chat page) and the same
chats in `~/qwen-chats`.

```bash
# install Ollama first: https://ollama.com/download   (and ffmpeg)
qwen-local setup           # once: the voice app's packages and voice models (~1-3 GB) in ~/.local/share/qwenzy
qwen-local start notes     # start the model and the voice app, print the page link, open the chat
qwen-local stop            # stop the voice app and unload the model from memory
```

- **Memory:** the default model needs ~40 GB of free memory. On a smaller PC, pick a smaller model, e.g.
  `QWENZY_MODEL=qwen3:8b qwen-local start notes`. For speech recognition, `QWENZY_STT_MODEL=small qwen-local setup`
  is lighter than the default `large-v3`.
- **The page** is served on `http://localhost:8765` for a browser on the same PC. Its End button is hidden: there's
  no server to delete. Phones need HTTPS for the microphone, so using it from a phone would need a secure tunnel
  (for example Tailscale); that isn't built.
- **Voice in the terminal** works the same as with Hetzner (Linux with PipeWire).
- `qwen-local status` shows what is running; `qwen-local link --new` makes a new page link.

## Costs

| What | Price |
|---|---|
| Server (CCX43, only while a session runs) | ~€0.47/hour, billed per started hour |
| Encrypted disk `qwen-data`, 50 GB, kept between sessions | ~€2.75/month |

Delete the disk in the Hetzner console if you stop using qwenzy. Its contents can't be read without the key on
your PC anyway.

## Security and privacy

- **The phone link** is a secret made fresh for every server, and it lets in only the first device that opens it.
  `qwen-web link --new` moves you to another device.
- **Chats** live on your PC in `~/qwen-chats/`. The server's copies sit on the encrypted disk.
  - The disk's key is only on your PC (`~/.config/qwen-web/volume.key`); the server holds it in memory only.
    **Back that key up.**
  - Sync never drops messages. If the PC and the phone both changed a chat, the phone's version is kept beside it
    as `<chat>.phone-<time>.json`.
- **The HTTPS certificate** is kept on the encrypted disk and reused by later sessions. Let's Encrypt gives out only
  5 certificates a week for the same address, and Hetzner often hands back the same IP.
- **Ollama** is never reachable from the internet. Only SSH (key only) and HTTPS are open.
- **The Hetzner API key** is given to the server, in memory only, so the phone's End button can delete the server.
  The web app itself can't read it. Anyone who broke into the server could use the key on your Hetzner project,
  so give qwenzy a project of its own.

## Settings

Environment variables (defaults in brackets):
- `QWENZY_SERVER_TYPE` [`ccx43`], `QWENZY_LOCATION` [`hel1`]
- `QWENZY_MODEL` [`hf.co/satellitedown/Qwen4-35B-A3B-Abliterated-GGUF:Q4_K_M`]: any model Ollama can pull. It
  has to fit in the server's 64 GB of memory. A copy is kept on the disk, so a second model needs a bigger disk.
- `QWENZY_VOLUME_GB` [`50`]: the default model alone needs ~36 GB
- `QWENZY_CHATS` [`~/qwen-chats`], `QWENZY_SSH_KEY` [`~/.ssh/qwenzy`]

Qwen's voice-mode rules live in `tts-test/voice-prompt.txt`: spoken style, replies roughly as long as your message,
and read past misheard words. Edit them freely.

## Layout

```
bin/          the commands; bin/qwenzy.py holds what they share (Hetzner API, paths, settings)
web/          phone page: app.py (FastAPI), static/index.html, server setup, disk and end scripts, systemd units
ios/          iPhone app (Swift): chat, hands-free with the phone locked, start/stop the server; see ios/README.md
cloud-init.yaml   server boot: Ollama, then the model from the disk or from Hugging Face
experiments/  measurements made while building this (boot times, speeds, voice and speech-to-text tests)
```

## What still needs a real test

These parts are built, but haven't been tried for real yet. If one fails for you, please open an issue.

- **The first start in an empty Hetzner project.** Everything was built in a project that already had the SSH key
  and the disk, so creating them hasn't run for real. The error messages for Hetzner's account limits were only
  checked with made-up errors.
- **`qwen-local` with a real model.** It was tested on a small PC with a stand-in for Ollama, plus the real voice
  app, voices and a small speech model. It hasn't run with real Ollama and a real model, and not on macOS.
- **Reusing the HTTPS certificate.** Checked with Caddy's own test certificates on a PC: a restart reused the stored
  one. It hasn't yet run on a real server with a Let's Encrypt certificate across two sessions.
- **The iPhone app** ([ios/](ios/README.md)). Only compile-checked on GitHub's macOS runner so far; hands-free with the
  phone locked hasn't run on a real phone yet.
- **Starting the server from the iPhone app** (`web/boot.py`). The encrypted hand-over of the disk key was tested on a
  PC against the same code; a real phone-started server hasn't run yet. Nor has the PC taking over a server the phone
  started, when `qwen-chat`, `qwen-web sync` or `qwen-session stop` does it by itself (`qwen-web adopt` by hand has worked).

## Known limits

- **On iPhone, the phone page's hands-free talk stops when the screen locks.** iOS pauses web pages. The iPhone app
  in [ios/](ios/README.md) is built for that.
- **The phone page uses Whisper large-v3** for speech to text. NB-Whisper Large is more accurate on Norwegian
  dialects but slower; see [experiments/03](experiments/03-speech-to-text.md).

## License

MIT, see [LICENSE](LICENSE).
