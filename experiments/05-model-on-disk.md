# 5. Model kept on the encrypted disk: boot times (2026-12-15)

**Question:** if the model is kept on the session-surviving Hetzner volume, how much faster does a session start,
and do replies get slower?

**Setup:** CCX43 in hel1, 50 GB volume `qwen-data` (LUKS2, ext4) attached at creation. At boot, `qwen-model`
(in `cloud-init.yaml`) waits for the disk to be unlocked, points Ollama's `OLLAMA_MODELS` at it, and either finds
the model there or downloads it from Hugging Face onto it. Times are counted from `qwen-session start`
(`boot-times.log`).

## Boot

| Step (seconds from start) | Before: no disk (2026-12-12) | Run 1: first time, HF → disk | Run 2: from disk |
|---|---|---|---|
| Server created | 23 | 1 | 1 |
| SSH up | 41 | 36 | 50 |
| Model on the server | 556 | 423 | 85 |
| Model loaded into memory | ~575 | 445 | 188 |
| **Ready** | **8–12 min** (5 sessions) | **7 min 25 s** | **3 min 07 s** |

- **Run 1:** downloaded 36 GB from Hugging Face straight onto the volume in 5 min 58 s (~100–120 MB/s, the same
  speed as onto the server's own disk). It's a one-time cost.
- **Run 2:** the model was found on the disk 35 s after SSH came up. Loading 35 GB from the volume into memory took
  1 min 42 s (~350 MB/s). The network volume is the slow part now, but it's still 2.4× faster than downloading.

## Replies

| Condition (same server, run 2) | Reply speed |
|---|---|
| Model read from the volume (default mmap), 32k context | 19.2–20.1 tok/s |
| Model copied fully into memory (`use_mmap: false`) | 19.7–19.8 tok/s |
| 8k context instead of 32k | 19.6–19.8 tok/s |

Keeping the model on the volume doesn't slow replies down. This server was slower than the one on 2026-12-12
(~25 tok/s), with the same CPU model (AMD EPYC-Milan) and the same Ollama version (0.40.22). It isn't the disk,
mmap or context size, so the likely cause is variation between physical hosts.

## Cost

The volume went from 10 GB to 50 GB, from ~€0.55 to ~€2.75 a month. Each session now saves ~4–9 minutes of server
time (at €0.47/h) and no longer depends on the model staying on Hugging Face.
