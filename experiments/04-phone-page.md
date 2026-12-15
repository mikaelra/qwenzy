# 4. Phone page: tests and live checks (2026-12-15)

## Automated, on a laptop (stand-in for Qwen, Whisper tiny, real Kokoro and Piper voices)

27 checks, all passing, covering:
- the page, and the login wall (no cookie, wrong link, forged cookie → refused)
- **one device per link:** the second device using the same link is refused; `link --new` logs the old one out
- spoken replies cut into sentences, in English and Norwegian; voice off sends no audio
- voice-mode instructions go only with the newest message and are never saved, and the context size matches the
  terminal chat (so Ollama never reloads the model between them)
- a second message while Qwen answers is refused (409)
- speech to text from both Android (webm/opus) and iPhone (mp4/aac) recordings
- the phone hanging up mid-answer: the full reply still finishes and is saved
- the End button, and path tricks in chat names

Sync rules, 6 checks, all passing: PC-only, phone-only, phone ahead, PC ahead, both changed (the phone's version is
kept beside it, nothing is lost), odd names skipped.

Bug found: the newest PyAV (19.x) doesn't fit faster-whisper 1.2.1 (`unexpected keyword 'metadata_errors'`).
The app decodes audio with ffmpeg instead.

## Live, on a real server and an iPhone

| Check | Result |
|---|---|
| HTTPS certificate (Caddy, `<ip>.sslip.io`) | valid |
| API without the link | 401 |
| Ollama port from the internet | closed |
| Encrypted disk | LUKS2, aes-xts-plain64, 512-bit key; unlock key only in memory, then removed |
| Voice chat in English and Norwegian | works |
| Phone messages synced back to the PC | works |
| End button on the phone | server deleted itself; disk kept and locked |
| Disk kept between servers | new server unlocked it and found the earlier chats |
| Hands-free talk, screen on | works |
| Hands-free talk, screen locked (iPhone, Chrome = WebKit) | **doesn't work**: iOS pauses the page. Tried: speech detection in an AudioWorklet and a looping silent audio keep-alive. Needs a native app. |
