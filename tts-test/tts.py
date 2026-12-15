"""Runs ON the Qwen server: speak stdin text with one engine, write <outdir>/<engine>.wav, print one JSON line."""
import glob, json, os, sys, time

engine, lang, out, models = sys.argv[1:5]
text = sys.stdin.read().strip()
threads = os.cpu_count()
path = os.path.join(out, f"{engine}.wav")
t = time.time()

if engine in ("kokoro", "piper"):
    import sherpa_onnx
    S = sherpa_onnx
    if engine == "kokoro":   # English: Kokoro-82M v1.0, voice af_sky
        d = glob.glob(os.path.join(models, "kokoro-multi-lang-v1_0"))[0]
        m = S.OfflineTtsModelConfig(kokoro=S.OfflineTtsKokoroModelConfig(
            model=f"{d}/model.onnx", voices=f"{d}/voices.bin", tokens=f"{d}/tokens.txt",
            data_dir=f"{d}/espeak-ng-data", lexicon=f"{d}/lexicon-us-en.txt,{d}/lexicon-zh.txt"), num_threads=threads)
        sid = 10  # af_sky (see ~/qwen4-hetzner/tts-test/voices: the en-NN number is the sid)
    else:                    # Norwegian: Piper talesyntese (bokmål)
        d = glob.glob(os.path.join(models, "vits-piper-no_NO-talesyntese-medium"))[0]
        m = S.OfflineTtsModelConfig(vits=S.OfflineTtsVitsModelConfig(
            model=glob.glob(f"{d}/*.onnx")[0], tokens=f"{d}/tokens.txt", data_dir=f"{d}/espeak-ng-data"),
            num_threads=threads)
        sid = 0
    tts = S.OfflineTts(S.OfflineTtsConfig(model=m))
    load = time.time() - t; t = time.time()
    a = tts.generate(text, sid=sid, speed=1.0)
    S.write_wave(path, a.samples, a.sample_rate)
    secs = len(a.samples) / a.sample_rate
else:                        # chatterbox: English model for en, multilingual model otherwise
    import torch, torchaudio
    torch.set_num_threads(threads)
    if lang == "en":
        from chatterbox.tts import ChatterboxTTS
        m = ChatterboxTTS.from_pretrained(device="cpu"); kw = {}
    else:
        from chatterbox.mtl_tts import ChatterboxMultilingualTTS
        m = ChatterboxMultilingualTTS.from_pretrained(device="cpu"); kw = {"language_id": lang}
    load = time.time() - t; t = time.time()
    wav = m.generate(text, **kw)
    torchaudio.save(path, wav, m.sr)
    secs = wav.shape[-1] / m.sr

print(json.dumps({"engine": engine, "wav": path, "audio_secs": round(secs, 1),
                  "synth_secs": round(time.time() - t, 1), "load_secs": round(load, 1)}), flush=True)
