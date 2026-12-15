# 2. Text-to-speech voices (2026-12-14)

Engines tried, all on CPU:

| Engine | Language | Voices | Speed on a low-power laptop (dual-core Pentium) |
|---|---|---|---|
| Kokoro-82M v1.0 (sherpa-onnx) | English | 28 (American/British, women/men) | ~27 s per ~8 s clip |
| Piper `no_NO-talesyntese-medium` (sherpa-onnx) | Norwegian | 1 | 2.0 s of audio in 1.0 s |
| Chatterbox (Resemble AI), multilingual | Norwegian + English, voice cloning | 1 built-in + clone from ~10 s | 2.3 s of audio in 178 s (+73 s to load) |

Chosen: Kokoro voice `af_sky` (speaker id 10) for English, Piper talesyntese for Norwegian. Chatterbox is too slow
for conversation on CPU. On the server, Kokoro and Piper keep up with Qwen's ~25 tokens/s when replies are spoken
sentence by sentence.

Gotchas found:
- sherpa-onnx 2.x broke Piper ("phoneme_codepoints is empty"): pin `sherpa-onnx<2`.
- Chatterbox's watermarker needs `pkg_resources`: pin `setuptools<81`. It also needs torch/torchaudio 2.6.0.
- A download piped straight into `tar` was silently cut short once (Kokoro "Protobuf parsing failed"): scripts use
  `set -o pipefail`.
- Kokoro's speaker ids follow the official voice list in alphabetical order (54 voices; `em_santa` appended last).

Hear every voice locally: `tts-test voices` (after rendering samples).
