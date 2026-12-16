#!/bin/bash
# Installs Qwen web on the Qwen server. Run as root by `qwen-web deploy` (in the background).
# Before this runs, deploy has put the app in /opt/qwen-web/app and config/token in /etc/qwen-web.
# Markers: /root/qwen-web-running while busy, /opt/qwen-web/web-up when the page is served,
# /opt/qwen-web/models/ready when voice is installed, /root/qwen-web-failed on error. Log: /root/qwen-web-setup.log
set -eo pipefail
exec > /root/qwen-web-setup.log 2>&1
touch /root/qwen-web-running
trap 'rm -f /root/qwen-web-running' EXIT
trap 'touch /root/qwen-web-failed' ERR
export DEBIAN_FRONTEND=noninteractive HOME=/root
REL=https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models
cfg() { python3 -c "import json,sys;print(json.load(open('/etc/qwen-web/config.json')).get(sys.argv[1],sys.argv[2]))" "$1" "$2"; }
HOST=$(cfg host "")
STT=$(cfg stt_model large-v3)

apt-get -o DPkg::Lock::Timeout=600 update -qq
apt-get -o DPkg::Lock::Timeout=600 install -y -qq python3-venv bzip2 caddy qrencode ffmpeg
python3 -m venv /opt/qwen-web/venv
/opt/qwen-web/venv/bin/pip install -q fastapi 'uvicorn[standard]' faster-whisper 'sherpa-onnx<2' numpy

# the page first, so text chat works while the voice models download.
# Caddy keeps its HTTPS certificate on the encrypted disk, so later sessions reuse it instead of asking
# Let's Encrypt again (it allows only 5 certificates a week for the same address; Hetzner often reuses the IP).
mkdir -p /var/lib/qwen-web/caddy
chown caddy:caddy /var/lib/qwen-web/caddy
chmod 700 /var/lib/qwen-web/caddy
cat > /etc/caddy/Caddyfile <<CADDY
{
	storage file_system {
		root /var/lib/qwen-web/caddy
	}
}

$HOST {
	request_body {
		max_size 50MB
	}
	reverse_proxy 127.0.0.1:8080 {
		flush_interval -1
	}
}
CADDY
ufw allow 80/tcp
ufw allow 443/tcp
cp /opt/qwen-web/app/qwen-web.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now qwen-web
systemctl restart caddy
touch /opt/qwen-web/web-up

# voice: Kokoro (English), Piper talesyntese (Norwegian), Whisper (speech to text)
mkdir -p /opt/qwen-web/models /opt/qwen-web/whisper
cd /opt/qwen-web/models
[ -f kokoro-multi-lang-v1_0/model.onnx ] || curl -fsSL $REL/kokoro-multi-lang-v1_0.tar.bz2 | tar xj
[ -d vits-piper-no_NO-talesyntese-medium ] || curl -fsSL $REL/vits-piper-no_NO-talesyntese-medium.tar.bz2 | tar xj
/opt/qwen-web/venv/bin/python -c "import sys; from faster_whisper import WhisperModel; WhisperModel(sys.argv[1], device='cpu', compute_type='int8', download_root='/opt/qwen-web/whisper')" "$STT"
chmod -R a+rX /opt/qwen-web
touch /opt/qwen-web/models/ready
