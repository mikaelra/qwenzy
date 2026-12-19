#!/usr/bin/env python3
"""Sets up a server the iPhone app started, so no PC is needed.

The PC sets a server up over SSH. The phone can't, so the server fetches the phone page's code itself (cloud-init)
and runs this. It listens once on port 8000 for the app to hand over what only the app knows: the chat disk's key,
the Hetzner key (kept in memory, for the End button) and the phone link. That goes over an encrypted channel:

  1. The app put a random one-time value S in the server's user data (only Hetzner and the app know it).
  2. This server makes a fresh X25519 key pair and shows its public key with HMAC(S, key), so the app knows the key
     is really this server's and not someone in between.
  3. The app encrypts the hand-over to that key (X25519 + HKDF + ChaCha20-Poly1305) and sends it.

So S alone (all Hetzner's settings ever hold) doesn't open anything. Then it does what 'qwen-web deploy' does on the
PC: unlock the disk, write the settings, start the install, and stops listening.
"""
import base64, hashlib, hmac, json, os, subprocess, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

APP = Path("/opt/qwen-web/app")
SRC = Path("/opt/qwenzy-src")
DISK = Path("/var/lib/qwen-web")
ETC = Path("/etc/qwen-web")
BOOT = json.loads(Path(os.environ.get("QWEN_BOOT_FILE", "/etc/qwen-boot.json")).read_text())
SECRET = bytes.fromhex(BOOT["secret"])
CONFIG = {"stt_model": "large-v3", "stt_language": "en", "kokoro_sid": 10, "speed": 1.0}   # as in qwen-web

KEY = X25519PrivateKey.generate()
PUB = KEY.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
PROOF = hmac.new(SECRET, b"qwenzy-boot-server" + PUB, hashlib.sha256).digest()
DONE = False


def log(msg):
    print(time.strftime("%H:%M:%S"), msg, flush=True)


def sh(cmd, stdin=None):
    r = subprocess.run(cmd, shell=True, input=stdin, capture_output=True)
    if r.returncode:
        raise RuntimeError(f"{cmd.split()[0]}...: {(r.stdout + r.stderr).decode(errors='replace').strip()[-400:]}")
    return r.stdout.decode(errors="replace")


def put(path, content, mode=0o640, owner="root:qwenweb"):
    p = Path(path)
    tmp = p.with_name(p.name + ".tmp")
    tmp.write_bytes(content if isinstance(content, bytes) else content.encode())
    sh(f"chown {owner} {tmp} && chmod {mode:o} {tmp} && mv {tmp} {p}")


def disk_file(name):
    """Settings the PC keeps on the chat disk for sessions it doesn't start (see qwen-web deploy)."""
    f = DISK / "etc" / name
    return f.read_text() if f.exists() else ""


def open_box(msg):
    their = X25519PublicKey.from_public_bytes(base64.b64decode(msg["pub"]))
    shared = KEY.exchange(their)
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=SECRET, info=b"qwenzy-boot").derive(shared)
    box = base64.b64decode(msg["box"])          # nonce (12) + ciphertext + tag (16), as CryptoKit's ChaChaPoly.combined
    return json.loads(ChaCha20Poly1305(key).decrypt(box[:12], box[12:], PUB))


def set_up(h):
    """The same steps as 'qwen-web deploy' on the PC."""
    log("unlocking the chat disk")
    out = sh("bash /opt/qwen-web/app/volume.sh", stdin=base64.b64decode(h["disk_key"]))
    log(out.strip())
    sh(" && ".join([
        "id qwenweb >/dev/null 2>&1 || useradd --system --home-dir /var/lib/qwen-web --shell /usr/sbin/nologin qwenweb",
        "mkdir -p /etc/qwen-web /var/lib/qwen-web/chats /var/lib/qwen-web/audio /run/qwen-web",
        "chmod 700 /run/qwen-web",
        "chown qwenweb:qwenweb /var/lib/qwen-web && chmod 711 /var/lib/qwen-web",
        "chown -R qwenweb:qwenweb /var/lib/qwen-web/chats /var/lib/qwen-web/audio",
        "chmod 700 /var/lib/qwen-web/chats /var/lib/qwen-web/audio",
        "for f in current .device; do [ -e /var/lib/qwen-web/$f ] && chown qwenweb:qwenweb /var/lib/qwen-web/$f; done; true",
        "chown root:qwenweb /etc/qwen-web && chmod 750 /etc/qwen-web"]))
    cfg = dict(CONFIG, host=h["host"], created=h["created"], price_hourly=h["price_hourly"], model=h["model"], ctx=h["ctx"])
    put(ETC / "config.json", json.dumps(cfg))
    put(ETC / "token", h["link_token"])
    put(ETC / "owner-key.sha", h["owner_key_sha"])
    put(ETC / "pc-key.sha", disk_file("pc-key.sha"))
    vp = SRC / "tts-test" / "voice-prompt.txt"
    put(ETC / "voice-prompt.txt", disk_file("voice-prompt.txt") or (vp.read_text() if vp.exists() else ""))
    put(ETC / "vocab.txt", disk_file("vocab.txt"))
    put("/run/qwen-web/hcloud-token", h["hcloud_token"], 0o600, "root:root")
    sh("cp /opt/qwen-web/app/qwen-end.path /opt/qwen-web/app/qwen-end.service /etc/systemd/system/ "
       "&& systemctl daemon-reload && systemctl enable --now qwen-end.path")
    # Its own systemd unit: boot.py runs as one, and when boot.py exits systemd stops everything it started
    # (a nohup'd child included).
    sh("[ -e /root/qwen-web-running ] || { rm -f /root/qwen-web-failed; "
       "systemd-run --unit=qwen-web-setup --collect bash /opt/qwen-web/app/setup.sh >/dev/null 2>&1; }")
    log("set up; the phone page is installing")


class Handler(BaseHTTPRequestHandler):
    def reply(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path != "/boot":
            return self.reply(404, {})
        self.reply(200, {"pub": base64.b64encode(PUB).decode(), "proof": base64.b64encode(PROOF).decode(),
                         "done": DONE})

    def do_POST(self):
        global DONE
        if self.path != "/boot":
            return self.reply(404, {})
        if DONE:
            return self.reply(409, {"error": "already set up"})
        try:
            n = int(self.headers.get("Content-Length", "0"))
            h = open_box(json.loads(self.rfile.read(min(n, 65536))))
        except Exception:
            time.sleep(1)
            return self.reply(400, {"error": "couldn't open the hand-over"})
        try:
            set_up(h)
        except Exception as e:
            log(f"FAILED: {e}")
            return self.reply(500, {"error": str(e)})
        DONE = True
        self.reply(200, {"ok": True})

    def log_message(self, *a):
        pass


def main():
    srv = HTTPServer(("0.0.0.0", 8000), Handler)
    srv.timeout = 5
    log("waiting for the app")
    deadline = time.time() + 3600
    while not DONE and time.time() < deadline:
        srv.handle_request()
    srv.server_close()
    subprocess.run("ufw delete allow 8000/tcp", shell=True)
    log("done" if DONE else "gave up waiting for the app")


if __name__ == "__main__":
    main()
