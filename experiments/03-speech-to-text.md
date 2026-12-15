# 3. Speech-to-text on a regional Norwegian dialect (2026-12-15)

Five clips (79 s in total) of one speaker talking a regional Norwegian dialect, recorded with a clip-on wireless
microphone (16 kHz mono). Each model ran on the server with int8 weights, beam size 5. Transcripts are left out on
purpose; the findings are summarised instead.

## Speed (seconds to transcribe each clip, 13.7–18.8 s of audio each)

| Model | Mode | Clip 1 | 2 | 3 | 4 | 5 | Total | vs. real time |
|---|---|---|---|---|---|---|---|---|
| Whisper large-v3 | Norwegian | 20.3 | 20.0 | 15.5 | 21.7 | 26.2 | 103.7 s | 1.31× |
| Whisper large-v3-turbo | Norwegian | 4.7 | 5.4 | 5.8 | 6.0 | 7.8 | 29.7 s | 0.37× |
| NB-Whisper Large (NbAiLab) | Norwegian | 23.2 | 20.3 | 16.8 | 21.5 | 29.8 | 111.6 s | 1.41× |
| Whisper large-v3 | English (on Norwegian speech) | 21.7 | 15.7 | 19.4 | 19.5 | 28.4 | 104.7 s | 1.32× |
| Whisper large-v3-turbo | English (on Norwegian speech) | 5.9 | 5.9 | 5.5 | 5.3 | 21.4 | 44.0 s | 0.55× |
| Parakeet-TDT-0.6B-v2 | English only | 0.9 | 0.9 | 1.6 | 1.0 | 1.2 | 5.6 s | 0.07× |

## Accuracy (compared side by side)

- **NB-Whisper Large: best.** Kept dialect word forms, caught a false start the others dropped, and got every
  content word in a nonsense-rhyme clip. (It also spelled a name differently from the others; not checked which
  is right.)
- **Whisper large-v3: nearly as good**, a few small slips.
- **Whisper large-v3-turbo: close**, more word-level slips (a wrong verb, odd spellings).
- **English mode on Norwegian speech:** Whisper *translates* to English instead (large-v3 kept the meaning well;
  turbo got stuck repeating a phrase on one clip). Parakeet is English-only and produced nonsense.

Takeaway: for Norwegian dialect, NB-Whisper Large is the most accurate but slower than real time on 16 CPU cores;
turbo is ~4× faster with more mistakes. The phone page currently uses Whisper large-v3 for both languages.

Run it yourself: `stt-test record`, then `stt-test run` (English) or `stt-test run --no` (Norwegian).
