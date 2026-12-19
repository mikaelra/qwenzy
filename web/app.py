"""Qwen web: continue your Qwen chats from a phone, by text or by voice.

Runs on the Qwen server behind Caddy (HTTPS). Talks to Ollama on 127.0.0.1:11434.
Speech to text: faster-whisper. Text to speech: Kokoro (English) and Piper (Norwegian) via sherpa-onnx.
Chats are JSON files in the same format as qwen-chat ({"model", "messages", "updated"}); the laptop
copies them in and out with qwen-web sync.
"""
import asyncio, hashlib, hmac, json, os, queue, re, secrets, subprocess, tempfile, threading, time, urllib.request, uuid
from pathlib import Path

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse, Response, StreamingResponse

ETC = Path(os.environ.get("QWEN_WEB_ETC", "/etc/qwen-web"))
DATA = Path(os.environ.get("QWEN_WEB_DATA", "/var/lib/qwen-web"))
MODELS = Path(os.environ.get("QWEN_WEB_MODELS", "/opt/qwen-web/models"))
WHISPER_DIR = Path(os.environ.get("QWEN_WEB_WHISPER", "/opt/qwen-web/whisper"))
OLLAMA = os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434")
STATIC = Path(__file__).parent / "static"
CHATS, AUDIO = DATA / "chats", DATA / "audio"

CFG = json.loads((ETC / "config.json").read_text())
COOKIE = "qwen_web"
DEVICE = DATA / ".device"        # the one phone let in with the current link: {"link": sha256(token), "cookie": sha256(cookie)}
MODEL = CFG.get("model", "hf.co/satellitedown/Qwen4-35B-A3B-Abliterated-GGUF:Q4_K_M")
CTX = int(CFG.get("ctx", 32768))  # same as qwen-chat, so Ollama never reloads the model between them
LOCAL = bool(CFG.get("local"))     # running on the user's own PC (qwen-local): there is no server to end
NAME_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
THREADS = os.cpu_count() or 4


def read_opt(p):
    try:
        return p.read_text().strip()
    except FileNotFoundError:
        return ""


VOICE_PROMPT = read_opt(ETC / "voice-prompt.txt")
VOCAB = read_opt(ETC / "vocab.txt")

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)


# ---------- auth: the link from the PC lets in exactly one device ----------

def sha(s):
    return hashlib.sha256(s.encode()).hexdigest()


def token_hash():
    return sha((ETC / "token").read_text().strip())   # re-read: 'qwen-web link --new' replaces it


def device():
    try:
        d = json.loads(DEVICE.read_text())
        return d if d.get("link") == token_hash() else None
    except Exception:
        return None


def pc_ok(req: Request):
    """The terminal chat on the PC (qwen-chat) comes in over its SSH tunnel with its own key, so voice in the
    terminal never uses up the one-device phone link. Only the key's hash is on the server."""
    want, got = read_opt(ETC / "pc-key.sha"), req.headers.get("x-qwen-pc", "")
    return bool(want and got) and hmac.compare_digest(sha(got), want)


def need(req: Request):
    if pc_ok(req):
        return
    d = device()
    if not d or not hmac.compare_digest(sha(req.cookies.get(COOKIE, "")), d["cookie"]):
        raise HTTPException(401, "not logged in")


LOGIN_LOCK = threading.Lock()


def owner_ok(key):
    """The iPhone app's own login: a key made from your Hetzner API key, so the app can get into any session it
    has the Hetzner key for, without a QR. Only its hash is on the server. It replaces the device that is in."""
    want = read_opt(ETC / "owner-key.sha")
    return bool(want and key) and hmac.compare_digest(sha(key), want)


@app.post("/api/login")
async def login(req: Request):
    body = await req.json()
    k, owner = str(body.get("k", "")), str(body.get("owner", ""))
    with LOGIN_LOCK:
        if owner:
            if not owner_ok(owner):
                await asyncio.sleep(1)
                raise HTTPException(401, "wrong owner key")
        elif not hmac.compare_digest(sha(k), token_hash()):
            await asyncio.sleep(1)
            raise HTTPException(401, "wrong link")
        elif device():
            raise HTTPException(403, "used")
        cookie = secrets.token_urlsafe(32)
        tmp = DEVICE.with_suffix(".tmp")
        tmp.write_text(json.dumps({"link": token_hash(), "cookie": sha(cookie), "at": time.strftime("%Y-%m-%d %H:%M")}))
        os.chmod(tmp, 0o600)
        tmp.replace(DEVICE)
    r = JSONResponse({"ok": True})
    r.set_cookie(COOKIE, cookie, max_age=2 * 86400, httponly=True, secure=True, samesite="strict")
    return r


@app.get("/")
def index():
    return FileResponse(STATIC / "index.html", headers={"Cache-Control": "no-store"})


# ---------- chats ----------

def chat_path(name):
    if not NAME_RE.fullmatch(name):
        raise HTTPException(400, "bad chat name")
    return CHATS / f"{name}.json"


def load(name):
    p = chat_path(name)
    return json.loads(p.read_text()) if p.exists() else {"model": MODEL, "messages": []}


def save_turn(name, user, reply):
    """Append one exchange to the file as it is now (the laptop may have synced in between)."""
    chat = load(name)
    chat["messages"] += [{"role": "user", "content": user}, {"role": "assistant", "content": reply}]
    chat["updated"] = time.strftime("%Y-%m-%d %H:%M")
    p = chat_path(name)
    tmp = p.with_suffix(".tmp")
    tmp.write_text(json.dumps(chat, ensure_ascii=False, indent=1))
    os.chmod(tmp, 0o600)
    tmp.replace(p)


@app.get("/api/chats")
def chats(req: Request):
    need(req)
    out = []
    for f in sorted(CHATS.glob("*.json"), key=lambda f: f.stat().st_mtime, reverse=True):
        try:
            c = json.loads(f.read_text())
            out.append({"name": f.stem, "messages": len(c["messages"]), "updated": c.get("updated", "")})
        except Exception:
            pass
    return {"current": read_opt(DATA / "current"), "chats": out}


@app.get("/api/chat/{name}")
def get_chat(name: str, req: Request):
    need(req)
    c = load(name)
    return {"name": name, "messages": c["messages"], "updated": c.get("updated", "")}


# ---------- voice models ----------

class Voice:
    def __init__(self):
        self.stt = None
        self.tts = {}
        self.state = "installing"     # installing -> loading -> ready | error
        self.error = ""
        self.stt_lock = threading.Lock()
        self.tts_lock = threading.Lock()

    def load(self):
        while not (MODELS / "ready").exists():
            time.sleep(5)
        self.state = "loading"
        try:
            import sherpa_onnx as S
            from faster_whisper import WhisperModel
            k = MODELS / "kokoro-multi-lang-v1_0"
            self.tts["en"] = (S.OfflineTts(S.OfflineTtsConfig(model=S.OfflineTtsModelConfig(
                kokoro=S.OfflineTtsKokoroModelConfig(
                    model=str(k / "model.onnx"), voices=str(k / "voices.bin"), tokens=str(k / "tokens.txt"),
                    data_dir=str(k / "espeak-ng-data"), lexicon=str(k / "lexicon-us-en.txt")),
                num_threads=THREADS))), int(CFG.get("kokoro_sid", 10)))
            p = MODELS / "vits-piper-no_NO-talesyntese-medium"
            self.tts["no"] = (S.OfflineTts(S.OfflineTtsConfig(model=S.OfflineTtsModelConfig(
                vits=S.OfflineTtsVitsModelConfig(
                    model=str(next(p.glob("*.onnx"))), tokens=str(p / "tokens.txt"),
                    data_dir=str(p / "espeak-ng-data")),
                num_threads=THREADS))), 0)
            self.stt = WhisperModel(CFG.get("stt_model", "large-v3"), device="cpu", compute_type="int8",
                                    cpu_threads=THREADS, download_root=str(WHISPER_DIR), local_files_only=True)
            self.state = "ready"
        except Exception as e:
            self.state, self.error = "error", f"{type(e).__name__}: {e}"

    def transcribe(self, path, lang):
        import numpy as np
        # ffmpeg reads whatever the phone sends (webm/opus, mp4/aac, ogg); 16 kHz mono like Whisper wants
        pcm = subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-i", path, "-f", "s16le", "-ac", "1",
                              "-ar", "16000", "-"], capture_output=True, check=True).stdout
        audio = np.frombuffer(pcm, np.int16).astype(np.float32) / 32768.0
        with self.stt_lock:
            segs, _ = self.stt.transcribe(audio, language=lang, beam_size=5,
                                          vad_filter=True, initial_prompt=VOCAB or None)
            return " ".join(s.text.strip() for s in segs).strip()

    def speak(self, text, lang):
        import sherpa_onnx as S
        tts, sid = self.tts[lang]
        with self.tts_lock:
            a = tts.generate(text, sid=sid, speed=float(CFG.get("speed", 1.0)))
        aid = uuid.uuid4().hex
        S.write_wave(str(AUDIO / f"{aid}.wav"), a.samples, a.sample_rate)
        return aid


VOICE = Voice()


@app.on_event("startup")
def startup():
    CHATS.mkdir(parents=True, exist_ok=True)
    AUDIO.mkdir(parents=True, exist_ok=True)
    threading.Thread(target=VOICE.load, daemon=True).start()


def qwen_ready():
    try:
        tags = json.loads(urllib.request.urlopen(f"{OLLAMA}/api/tags", timeout=3).read())
        return any(m.get("name") == MODEL or m.get("model") == MODEL for m in tags.get("models", []))
    except Exception:
        return False


@app.get("/api/status")
def status(req: Request):
    need(req)
    return {"voice": VOICE.state, "error": VOICE.error, "stt_model": CFG.get("stt_model", "large-v3"),
            "qwen": qwen_ready(), "created": CFG.get("created", ""), "price_hourly": CFG.get("price_hourly", 0),
            "ending": (DATA / "end-request").exists(), "local": LOCAL}


@app.post("/api/end")
def end(req: Request):
    """Ask root (qwen-end.path) to lock the chat disk and delete this server. Billing stops."""
    need(req)
    if LOCAL:
        raise HTTPException(400, "This runs on your own PC; stop it there with: qwen-local stop")
    (DATA / "end-request").write_text(time.strftime("%Y-%m-%d %H:%M:%S"))
    return {"ok": True}


@app.post("/api/stt")
async def stt(req: Request):
    need(req)
    if VOICE.state != "ready":
        raise HTTPException(503, f"speech recognition is {VOICE.state}")
    body = await req.body()
    if not body:
        raise HTTPException(400, "no audio")
    ctype = req.headers.get("content-type", "")
    suffix = ".wav" if "wav" in ctype else ".mp4" if "mp4" in ctype or "aac" in ctype else ".ogg" if "ogg" in ctype else ".webm"
    with tempfile.NamedTemporaryFile(suffix=suffix, dir=AUDIO) as f:
        f.write(body)
        f.flush()
        t = time.time()
        lang = "no" if req.query_params.get("lang") == "no" else "en"
        text = await asyncio.to_thread(VOICE.transcribe, f.name, lang)
    return {"text": text, "secs": round(time.time() - t, 1)}


@app.get("/api/audio/{aid}")
def audio(aid: str, req: Request):
    need(req)
    if not re.fullmatch(r"[0-9a-f]{32}", aid) or not (AUDIO / f"{aid}.wav").exists():
        raise HTTPException(404)
    return FileResponse(AUDIO / f"{aid}.wav", media_type="audio/wav")


@app.post("/api/tts")
async def tts_once(req: Request):
    """One piece of text to speech, as WAV. Used by the terminal chat, which plays it on the PC."""
    need(req)
    if VOICE.state != "ready":
        raise HTTPException(503, f"voice is {VOICE.state}")
    body = await req.json()
    text = MARKUP.sub("", str(body.get("text", ""))).strip()[:2000]
    if not text:
        raise HTTPException(400, "no text")
    lang = "no" if body.get("lang") == "no" else "en"
    aid = await asyncio.to_thread(VOICE.speak, text, lang)
    f = AUDIO / f"{aid}.wav"
    data = f.read_bytes()
    f.unlink(missing_ok=True)
    return Response(data, media_type="audio/wav")


def clean_audio():
    cutoff = time.time() - 3600
    for f in AUDIO.glob("*.wav"):
        if f.stat().st_mtime < cutoff:
            f.unlink(missing_ok=True)


# ---------- sending ----------

SENT = re.compile(r"[.!?…]+[\"'”’)\]]*\s+|\n+")
MARKUP = re.compile(r"[*_#`>|~]+")


def split_sentences(buf):
    """Cut finished sentences off the front of buf; short ones are joined so the voice doesn't stutter."""
    out, start = [], 0
    for m in SENT.finditer(buf):
        seg = buf[start:m.end()].strip()
        if seg and (len(seg) >= 40 or "\n" in m.group(0)):
            out.append(seg)
            start = m.end()
    return out, buf[start:]


def instructions(speak, lang):
    """Sent with the newest message only and never saved, so the saved chat stays the same as in qwen-chat
    and Ollama can reuse what it already read of the conversation."""
    parts = []
    if speak and VOICE_PROMPT:
        parts.append(VOICE_PROMPT)
    if speak or lang == "no":
        parts.append("Reply in Norwegian (bokmål)." if lang == "no" else "Reply in English.")
    if not parts:
        return ""
    return "\n\n[Instructions from the app, not written by the user:\n" + "\n".join(parts) + "]"


BUSY = threading.Lock()


@app.post("/api/chat/{name}/send")
async def send(name: str, req: Request):
    need(req)
    chat_path(name)
    body = await req.json()
    text = str(body.get("text", "")).strip()
    lang = "no" if body.get("lang") == "no" else "en"
    speak = bool(body.get("speak", True)) and VOICE.state == "ready"
    if not text:
        raise HTTPException(400, "empty message")
    if not qwen_ready():
        raise HTTPException(503, "Qwen is still downloading on the server")
    if not BUSY.acquire(blocking=False):
        raise HTTPException(409, "Qwen is still answering the previous message")

    history = load(name)["messages"]
    msgs = history + [{"role": "user", "content": text + instructions(speak, lang)}]
    events, sentences, stop = queue.Queue(), queue.Queue(), threading.Event()
    reply = [""]

    def llm():
        buf = ""
        try:
            r = urllib.request.urlopen(urllib.request.Request(
                f"{OLLAMA}/api/chat", json.dumps({"model": MODEL, "messages": msgs, "stream": True, "think": False,
                                                   "options": {"num_ctx": CTX}}).encode(),
                {"Content-Type": "application/json"}), timeout=900)
            for line in r:                # keeps going if the phone drops: the full reply is still saved
                d = json.loads(line)
                c = d.get("message", {}).get("content", "")
                if c:
                    reply[0] += c
                    events.put({"type": "text", "delta": c})
                    if speak:
                        done, buf = split_sentences(buf + c)
                        for s in done:
                            sentences.put(s)
                if d.get("done"):
                    events.put({"type": "stats", "prompt_tokens": d.get("prompt_eval_count", 0),
                                "reply_tokens": d.get("eval_count", 0),
                                "secs": round(d.get("total_duration", 0) / 1e9, 1)})
        except Exception as e:
            events.put({"type": "error", "msg": f"Qwen: {e}"})
        finally:
            saved = False
            if reply[0].strip():
                try:
                    save_turn(name, text, reply[0])
                    saved = True
                except Exception as e:
                    events.put({"type": "error", "msg": f"saving: {e}"})
            events.put({"type": "saved", "ok": saved})
            if speak and buf.strip():
                sentences.put(buf.strip())
            sentences.put(None)
            events.put({"type": "_llm_done"})
            BUSY.release()

    def tts():
        clean_audio()
        while (s := sentences.get()) is not None:
            if stop.is_set():
                continue
            s = MARKUP.sub("", s).strip()
            if not re.search(r"\w", s):
                continue
            try:
                events.put({"type": "audio", "id": VOICE.speak(s, lang)})
            except Exception as e:
                events.put({"type": "error", "msg": f"voice: {e}"})
        events.put({"type": "_tts_done"})

    threading.Thread(target=llm, daemon=True).start()
    if speak:
        threading.Thread(target=tts, daemon=True).start()
    else:
        sentences.put(None)
        events.put({"type": "_tts_done"})

    async def stream():
        finished, quiet = set(), 0
        try:
            while len(finished) < 2:
                try:
                    ev = await asyncio.to_thread(events.get, True, 0.5)
                    quiet = 0
                except queue.Empty:
                    quiet += 1
                    if quiet % 10 == 0:     # Qwen can think for minutes (first message: model load + whole chat);
                        yield json.dumps({"type": "wait"}) + "\n"   # keep the line busy so no one gives up
                    continue
                if ev["type"] in ("_llm_done", "_tts_done"):
                    finished.add(ev["type"])
                else:
                    yield json.dumps(ev) + "\n"
            yield json.dumps({"type": "done"}) + "\n"
        finally:
            stop.set()          # phone gone: stop making audio nobody hears; Qwen's reply still finishes and is saved

    return StreamingResponse(stream(), media_type="application/x-ndjson",
                             headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})
