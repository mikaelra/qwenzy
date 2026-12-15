#!/bin/bash
# Puts the qwenzy commands on your PATH (links in ~/.local/bin to this folder), then runs the first-time setup.
set -e
cd "$(dirname "$0")"
python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' || { echo "qwenzy needs Python 3.11 or newer."; exit 1; }
command -v ssh >/dev/null && command -v ssh-keygen >/dev/null || { echo "qwenzy needs ssh and ssh-keygen (OpenSSH)."; exit 1; }
mkdir -p ~/.local/bin
for f in bin/qwen-session bin/qwen-chat bin/qwen-web bin/qwen-local bin/stt-test bin/tts-test; do
  chmod +x "$f"
  ln -sf "$PWD/$f" ~/.local/bin/"$(basename "$f")"
done
echo "Linked the commands into ~/.local/bin."
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "Add ~/.local/bin to your PATH, e.g.: echo 'export PATH=\$HOME/.local/bin:\$PATH' >> ~/.bashrc";; esac
exec ~/.local/bin/qwen-session setup
