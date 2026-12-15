#!/bin/bash
# Used by 'qwen-session stop' from the PC before it deletes the server.
systemctl stop qwen-web caddy ollama 2>/dev/null   # Ollama keeps the model open on the disk
sync
mountpoint -q /var/lib/qwen-web && umount /var/lib/qwen-web
[ -e /dev/mapper/qwen-data ] && cryptsetup close qwen-data
echo locked
