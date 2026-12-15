#!/bin/bash
# Ends the session from the phone: runs as root when the web app (which is not root) leaves
# /var/lib/qwen-web/end-request. Locks the chat disk, then deletes this server through the Hetzner API.
# The API key is only in memory (/run/qwen-web) and only for this project (qwen-test).
exec >> /root/qwen-end.log 2>&1
echo "end requested $(date -u +%FT%TZ)"
rm -f /var/lib/qwen-web/end-request
systemctl stop qwen-web caddy ollama   # Ollama keeps the model open on the disk
sync
umount /var/lib/qwen-web && cryptsetup close qwen-data && echo "chat disk locked"
ID=$(curl -fsS http://169.254.169.254/hetzner/v1/metadata/instance-id)
for i in 1 2 3 4 5; do
  curl -fsS -X DELETE -H "Authorization: Bearer $(cat /run/qwen-web/hcloud-token)" \
    "https://api.hetzner.cloud/v1/servers/$ID" && { echo "delete accepted"; exit 0; }
  sleep 10
done
echo "delete FAILED"
