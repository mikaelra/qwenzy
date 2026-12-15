# qwenzy

A private, self-hosted Qwen you talk to from the PC or the phone, by text or by voice.
A Hetzner server is created when a session starts and deleted when it ends, so you only pay while you use it.

- **Model:** Qwen4-35B-A3B abliterated (GGUF Q4_K_M) on Ollama, on a Hetzner CCX43 in Helsinki (~€0.47/h).
- **Chats:** stored on the PC in `~/qwen-chats/`. The server only holds copies.
- **Phone page:** HTTPS page on the server, with voice in and out and hands-free talk (screen on).
- **Voice:** Whisper for speech to text. Kokoro `af_sky` speaks English, Piper "talesyntese" speaks Norwegian.

## Commands

| Command | What it does |
|---|---|
| `qwen-session start [chat]` | Create the server (~10 min), install the phone page, show its QR code, open the chat |
| `qwen-session chat [chat]` | Open a chat on the running server |
| `qwen-session web` | Show the phone link and its QR code again |
| `qwen-session status` | Is a server running, for how long, cost so far |
| `qwen-session stop` | Save the phone's chats, lock the chat disk, delete the server |
| `qwen-chat [chat]` / `qwen-chat -l` | Chat in the terminal / list chats |
| `qwen-web link --new` | New phone link; the phone using the old one is logged out |
| `qwen-web sync <chat>` / `--all` | Sync chats between the PC and the server by hand |
| `stt-test record` / `run [--no]` | Record clips, then compare speech-to-text models on your voice (English, or Norwegian with NB-Whisper) |
| `tts-test ask [--no] "..."` / `voices` | Hear Qwen answer aloud / hear every available voice |

## The phone page

- **One device per link.** The QR link opens the page once: the first device in is the only one let in.
  The key is new for every server.
- **You can switch the PC off** once the phone is in. The server finishes installing by itself.
  The **End** button on the phone deletes the server, using a Hetzner key that the server holds only in memory.
  The key works only for this Hetzner project.
- **Chats survive ending from the phone.** They sit on an encrypted Hetzner volume, `qwen-data` (10 GB, LUKS2).
  The volume's key exists only on the PC, in `~/.config/qwen-web/volume.key`; back it up.
  The next `qwen-session start` brings the phone's messages into `~/qwen-chats/`.
- **Sync never drops messages.** If the PC and the phone both changed a chat, the phone's version is kept next to
  it as `<chat>.phone-<time>.json`.
- **Voice mode rules** are in `tts-test/voice-prompt.txt`: spoken style, replies roughly as long as your message,
  and read past misheard words. They're sent with the newest message only and never saved, so Ollama can
  reuse what it already read of the chat.

## Layout

```
bin/          the commands (linked from ~/.local/bin)
web/          phone page: app.py (FastAPI), static/index.html, setup.sh, disk + end scripts, systemd units
cloud-init.yaml   server boot: Ollama + model download
stt-test/transcribe.py   speech-to-text comparison (runs on the server)
tts-test/     tts.py (runs on the server), voice-prompt.txt
```

Not in the repo, on purpose: chats, keys, recordings, test results, `stt-test/vocab.txt`, logs.

## Not done yet

- Talking with the screen off needs a native iPhone app; iOS stops a web page's microphone when the screen locks.
- Pick the speech-to-text model for the phone. It uses Whisper large-v3 now; NB-Whisper Large was the most accurate
  on Norwegian dialect in testing.
