#!/usr/bin/env bash
# Copies the server's backups to this computer. Run it on your Mac: server/deploy/fetch-backup.sh root@api.example.org
# They stay encrypted, and are deleted here after 90 days.
# Usage: fetch-backup.sh <user@server> [folder on this computer]
set -euo pipefail
umask 077
server=${1:-}
to=${2:-$HOME/Merinde backups}
if [ -z "$server" ] || [[ $server == -* ]]; then
  echo "usage: $0 <user@server> [folder on this computer]" >&2
  exit 2
fi
mkdir -p "$to"

# aside-*: what was there before a restore, or before an update went back.
# --ignore-existing: a finished backup never changes, so a copy we have can't be replaced by a damaged one.
rsync --recursive --times --ignore-existing --include='merinde-*.tar.age' --include='aside-*.tar.age' --exclude='*' "$server:/var/backups/merinde/" "$to/" \
  || { echo "NOT COPIED: the server doesn't answer, or it doesn't know this computer. Try: ssh $server" >&2; exit 1; }

newest=$(find "$to" -maxdepth 1 -name 'merinde-*.tar.age' -size +0 | sort | tail -n 1)
if [ -z "$newest" ]; then
  echo "THE SERVER HAS NO BACKUPS. On the server, run: sudo merinde backup" >&2
  exit 1
fi
[ "$(head -c 21 "$newest")" = "age-encryption.org/v1" ] || { echo "$newest isn't a backup" >&2; exit 1; }
if [ -n "$(find "$newest" -mmin +2160)" ]; then
  echo "THE NEWEST BACKUP IS TOO OLD: $(basename "$newest"). On the server, run: sudo merinde status" >&2
  exit 1
fi
find "$to" -maxdepth 1 -type f \( -name 'merinde-*.tar.age' -o -name 'aside-*.tar.age' \) -mtime +90 -delete
echo "All right. The newest is $newest ($(du -h "$newest" | cut -f1 | tr -d ' '))"
