# 1. Boot timeline and model speed (2026-12-12)

Model: `hf.co/satellitedown/Qwen4-35B-A3B-Abliterated-GGUF:Q4_K_M` (~36 GB in memory), Ollama 0.40.22, CPU only.

## Boot (first session, model downloaded from Hugging Face)

| Step | Time from start |
|---|---|
| Server created | 0:23 (includes one retry: the SSH key was being registered at the same moment) |
| SSH up | 0:41 |
| Model download started | 1:32 |
| Model downloaded | 9:16 (download itself 7 min 44 s, ~78 MB/s) |
| First reply finished | 9:51 |

Later sessions, start to ready: 8 min 15 s, 12 min 10 s, 10 min 12 s, 10 min 41 s. The download is most of it.

## Speed

| Test | Prompt | Reply | Time to first token |
|---|---|---|---|
| Cold, short prompt | 27 tok @ 57 tok/s | 64 tok @ 25.5 tok/s | 19.9 s (19.4 s is loading the model) |
| Warm, short prompt | 35 tok @ 63 tok/s | 400 tok @ 25.0 tok/s | 0.6 s |
| 2,100-token prompt | 2,113 tok @ 88 tok/s | 41 tok @ 24.3 tok/s | 24.1 s |
| Warm, long reply | 40 tok @ 65 tok/s | 700 tok @ 24.9 tok/s | 0.7 s |

Memory while loaded: ~23 GB used by Ollama, the rest page cache. Replies come at ~25 tokens/s regardless of length;
reading a long prompt is the slow part (~75–90 tok/s), which is why qwen-session pre-reads a saved chat at start.
