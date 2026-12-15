#!/bin/bash
# Unlocks (first time: creates) the encrypted chat disk and mounts it on /var/lib/qwen-web.
# Key on stdin; it is only used here and never written to disk.
set -eo pipefail
command -v cryptsetup >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y -qq cryptsetup-bin
DEV=$(ls /dev/disk/by-id/scsi-0HC_Volume_* | head -1)
[ -b "$DEV" ] || { echo "no chat disk attached"; exit 1; }
mkdir -p /run/qwen-web && chmod 700 /run/qwen-web
KEY=/run/qwen-web/volume.key
umask 077; cat > $KEY
NEW=
if ! cryptsetup isLuks "$DEV"; then
  if [ -n "$(blkid -o value -s TYPE "$DEV" 2>/dev/null)" ]; then echo "chat disk has an unexpected filesystem; not touching it"; rm -f $KEY; exit 1; fi
  cryptsetup luksFormat --batch-mode --type luks2 --key-file $KEY "$DEV"
  NEW=1
fi
[ -e /dev/mapper/qwen-data ] || cryptsetup open --key-file $KEY "$DEV" qwen-data
rm -f $KEY
[ -n "$(blkid -o value -s TYPE /dev/mapper/qwen-data 2>/dev/null)" ] || { mkfs.ext4 -q -L qwen-data /dev/mapper/qwen-data; NEW=1; }
mkdir -p /var/lib/qwen-web
mountpoint -q /var/lib/qwen-web || mount /dev/mapper/qwen-data /var/lib/qwen-web
echo "chat disk ${NEW:+created and }unlocked"
