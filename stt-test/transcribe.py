"""Runs ON the Qwen server: transcribe every clip in a folder with three models, print JSON lines."""
import glob, json, os, sys, time, wave
import numpy as np

clips = sorted(glob.glob(os.path.join(sys.argv[1], "*.wav")))
vocab = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else None
whisper_models = sys.argv[3].split(",") if len(sys.argv) > 3 else ["large-v3", "large-v3-turbo"]
parakeet_dir = sys.argv[4] if len(sys.argv) > 4 else "/opt/stt/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8"
lang = sys.argv[5] if len(sys.argv) > 5 else "en"          # "no" = Norwegian
threads = os.cpu_count()


def load(path):
    with wave.open(path) as w:
        assert w.getnchannels() == 1 and w.getsampwidth() == 2, "need 16-bit mono wav"
        a = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768
        return a, w.getframerate()


audio = {c: load(c) for c in clips}
for c, (a, sr) in audio.items():
    print(json.dumps({"clip": os.path.basename(c), "seconds": round(len(a) / sr, 1)}), flush=True)

from faster_whisper import WhisperModel
for name in whisper_models:
    m = WhisperModel(name, device="cpu", compute_type="int8", cpu_threads=threads)
    for c, (a, sr) in audio.items():
        assert sr == 16000, "whisper input must be 16 kHz"
        t = time.time()
        segs, _ = m.transcribe(a, language=lang, beam_size=5, initial_prompt=vocab)
        text = " ".join(s.text.strip() for s in segs)
        print(json.dumps({"clip": os.path.basename(c), "model": ("nb-whisper-large" if "nb-whisper" in name else f"whisper-{name}"), "text": text,
                          "secs": round(time.time() - t, 1)}), flush=True)
    del m

if parakeet_dir == "-":       # Parakeet only knows English
    sys.exit(0)
import sherpa_onnx
f = lambda part: glob.glob(os.path.join(parakeet_dir, f"{part}*.onnx"))[0]
rec = sherpa_onnx.OfflineRecognizer.from_transducer(
    encoder=f("encoder"), decoder=f("decoder"), joiner=f("joiner"),
    tokens=os.path.join(parakeet_dir, "tokens.txt"), num_threads=threads, model_type="nemo_transducer")
for c, (a, sr) in audio.items():
    t = time.time()
    s = rec.create_stream(); s.accept_waveform(sr, a); rec.decode_stream(s)
    print(json.dumps({"clip": os.path.basename(c), "model": "parakeet-tdt-0.6b-v2", "text": s.result.text.strip(),
                      "secs": round(time.time() - t, 1)}), flush=True)
