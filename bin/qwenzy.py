"""Shared settings and helpers for the qwenzy commands (qwen-session, qwen-chat, qwen-web, stt-test, tts-test).

Everything talks to Hetzner through its HTTP API with your API key; no other Hetzner tool is needed.
The key is looked up in this order: $HCLOUD_TOKEN, ~/.config/qwenzy/hcloud-token (made by 'qwen-session setup'),
then the active context of the hcloud CLI if you happen to use it.

Settings can be changed with environment variables (defaults in brackets):
  QWENZY_SERVER_TYPE [ccx43]  QWENZY_LOCATION [hel1]  QWENZY_VOLUME_GB [50]
  QWENZY_MODEL [hf.co/satellitedown/Qwen4-35B-A3B-Abliterated-GGUF:Q4_K_M] (any Ollama model name)
  QWENZY_CTX [32768] (tokens of a chat the model keeps)
  QWENZY_LOCAL_DIR [~/.local/share/qwenzy]  QWENZY_LOCAL_PORT [8765]  QWENZY_OLLAMA_URL [http://127.0.0.1:11434]
  QWENZY_CHATS [~/qwen-chats]  QWENZY_SSH_KEY [~/.ssh/qwenzy, or ~/.ssh/qwen4_hetzner if that exists]
"""
import json, os, subprocess, sys, time, urllib.error, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent          # the repo; logs, clips and results stay here, git-ignored
CONFIG = Path.home() / ".config" / "qwenzy"
WEB_CONFIG = Path.home() / ".config" / "qwen-web"       # phone-link session + chat-disk key
CHATS = Path(os.environ.get("QWENZY_CHATS", Path.home() / "qwen-chats"))
KNOWN = Path.home() / ".config" / "qwen-chat" / "known_hosts"

MODEL = os.environ.get("QWENZY_MODEL", "hf.co/satellitedown/Qwen4-35B-A3B-Abliterated-GGUF:Q4_K_M")
CTX = int(os.environ.get("QWENZY_CTX", "32768"))      # tokens the model keeps of a chat
# running on your own PC instead of Hetzner (qwen-local)
LOCAL_DIR = Path(os.environ.get("QWENZY_LOCAL_DIR", Path.home() / ".local" / "share" / "qwenzy"))
LOCAL_PORT = int(os.environ.get("QWENZY_LOCAL_PORT", "8765"))
OLLAMA_LOCAL = os.environ.get("QWENZY_OLLAMA_URL", "http://127.0.0.1:11434")
SERVER = "qwen4"
SERVER_TYPE = os.environ.get("QWENZY_SERVER_TYPE", "ccx43")
LOCATION = os.environ.get("QWENZY_LOCATION", "hel1")
IMAGE = "ubuntu-24.04"
VOLUME = "qwen-data"
VOLUME_GB = int(os.environ.get("QWENZY_VOLUME_GB", "50"))
SSH_KEY_NAME = "qwen4-hetzner"                          # name of the public key inside your Hetzner project


def _default_key():
    if os.environ.get("QWENZY_SSH_KEY"):
        return Path(os.environ["QWENZY_SSH_KEY"]).expanduser()
    old = Path.home() / ".ssh" / "qwen4_hetzner"
    return old if old.exists() else Path.home() / ".ssh" / "qwenzy"


KEY = _default_key()
API = "https://api.hetzner.cloud/v1"


# ---------- API key ----------

def token(required=True):
    if os.environ.get("HCLOUD_TOKEN"):
        return os.environ["HCLOUD_TOKEN"].strip()
    f = CONFIG / "hcloud-token"
    if f.exists():
        return f.read_text().strip()
    cli = Path.home() / ".config" / "hcloud" / "cli.toml"
    if cli.exists():
        import tomllib
        c = tomllib.loads(cli.read_text())
        for x in c.get("contexts", []):
            if x.get("name") == c.get("active_context"):
                return x["token"]
    if required:
        sys.exit("No Hetzner API key found. Run 'qwen-session setup' (or set HCLOUD_TOKEN).")
    return None


def save_token(t):
    CONFIG.mkdir(parents=True, exist_ok=True)
    os.chmod(CONFIG, 0o700)
    f = CONFIG / "hcloud-token"
    f.write_text(t.strip() + "\n")
    os.chmod(f, 0o600)


# ---------- Hetzner API ----------

class ApiError(Exception):
    def __init__(self, msg, code=""):
        super().__init__(msg)
        self.code = code   # Hetzner's error code, e.g. resource_limit_exceeded


def api(method, path, body=None, tok=None):
    req = urllib.request.Request(API + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": f"Bearer {tok or token()}",
                                          "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        code = ""
        try:
            err = json.loads(e.read())["error"]
            msg, code = err["message"], err.get("code", "")
        except Exception:
            msg = str(e)
        raise ApiError(f"Hetzner API {method} {path}: {msg}", code) from None


def wait_action(action, what="Hetzner"):
    while action and action["status"] == "running":
        time.sleep(2)
        action = api("GET", f"/actions/{action['id']}")["action"]
    if action and action["status"] == "error":
        raise ApiError(f"{what} failed: {action.get('error', {}).get('message')}")


def server():
    s = api("GET", f"/servers?name={SERVER}")["servers"]
    return s[0] if s else None


def volume():
    v = api("GET", f"/volumes?name={VOLUME}")["volumes"]
    return v[0] if v else None


def hourly_price(type_name=SERVER_TYPE, location=LOCATION):
    t = api("GET", f"/server_types?name={type_name}")["server_types"][0]
    return float(next(p for p in t["prices"] if p["location"] == location)["price_hourly"]["gross"])


def server_ip():
    """IP of the running server ($QWEN_IP wins, so scripts started by qwen-session skip the API call)."""
    if os.environ.get("QWEN_IP"):
        return os.environ["QWEN_IP"]
    s = server()
    if not s:
        sys.exit("No Qwen server running. Start one with: qwen-session start")
    return s["public_net"]["ipv4"]["ip"]


# ---------- SSH ----------

def ensure_ssh_key():
    if not KEY.exists():
        KEY.parent.mkdir(mode=0o700, exist_ok=True)
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "qwenzy", "-f", str(KEY)], check=True)
    return (KEY.parent / (KEY.name + ".pub")).read_text().strip()


def ssh_opts(timeout=10):
    KNOWN.parent.mkdir(parents=True, exist_ok=True)
    return ["-i", str(KEY), "-o", "BatchMode=yes", "-o", f"ConnectTimeout={timeout}",
            "-o", "StrictHostKeyChecking=accept-new", "-o", f"UserKnownHostsFile={KNOWN}"]
