#!/usr/bin/env bash
# Copies the server's backups to this computer. Run it on your Mac: server/deploy/fetch-backup.sh root@api.example.org
# They stay encrypted. Those older than 90 days are deleted here at every run, but never the newest one.
# Usage: fetch-backup.sh <user@server> [folder on this computer]
#
# A backup is merinde-<time>.tar.age, or aside-<time>.tar.age for what was there before a restore or before an update
# went back. Its photos are files of their own, which it shares with other backups; <its name>.photos lists them. The
# server writes the list before the backup, and deletes it after. An old backup without a list has no photos.
#
# The order here: see which backups there are, copy the photos they need, then each backup with its list. So a backup
# that is here has its photos, and a list that is here keeps them. This is bash 3.2 and the Mac's own rsync.
set -euo pipefail
umask 077
export LC_ALL=C
server=${1:-}
to=${2:-$HOME/Merinde backups}
if [ -z "$server" ] || [[ $server == -* ]]; then
  echo "usage: $0 <user@server> [folder on this computer]" >&2
  exit 2
fi
from=/var/backups/merinde
mkdir -p "$to/photos"
new=$(mktemp -d "$to/.new.XXXXXX") # on the same disk, so what is complete can be moved
trap 'rm -rf "$new"' EXIT

not_copied() {
  cat "$new/problems" >&2 2>/dev/null || true
  echo "NOT COPIED: $1" >&2
  exit 1
}
no_answer="the server doesn't answer, or it doesn't know this computer. Try: ssh $server"
# shellcheck disable=SC2029 # our own path
look() { ssh "$server" "ls $from"; }
# copy <file with names> <folder on the server> <folder here>. What isn't there any more is no mistake: the server
# deletes old backups. Whether everything came is looked at afterwards.
copy() {
  [ -s "$1" ] || return 0
  # Not --files-from: with that the Mac's rsync copies nothing at all when one of them is gone.
  # --ignore-existing: a finished file never changes, so a copy we have can't be replaced by a damaged one.
  rsync --recursive --times --ignore-existing --include-from="$1" --exclude='*' "$server:$2/" "$3/" >> "$new/problems" 2>&1 || true
}
has() { grep -qFx -- "$2" "$1"; }
# Not here yet, or without the list that the server has for it.
wanted() { # <what the server has> <backup>
  [ ! -s "$to/$2" ] || { [ ! -e "$to/${2%.tar.age}.photos" ] && has "$1" "${2%.tar.age}.photos"; }
}
lists() { find "$@" -maxdepth 1 -type f -name '*.photos' -exec cat {} +; }
backups_here() { find "$to" -maxdepth 1 -type f -name "$1-*.tar.age" -size +0 | sort; } # merinde | aside
# People were told how long what they deleted stays in copies. So this comes before anything that can stop the script.
# But the newest one stays whatever its age: the server may be gone.
delete_old() {
  local keep one
  keep=$(backups_here merinde | tail -n 1)
  [ -n "$keep" ] || keep=$(backups_here aside | tail -n 1)
  find "$to" -maxdepth 1 -type f \( -name 'merinde-*.tar.age' -o -name 'aside-*.tar.age' \) -mmin +129600 | while read -r one; do
    [ "$one" = "$keep" ] || rm -f "$one"
  done
}
photos_here() { find "$to/photos" -type f -name '*.age' -size +0 | sed 's|.*/||' | sort; }

delete_old
look > "$new/first" || not_copied "$no_answer"
mkdir "$new/backups"
: > "$new/wanted"
: > "$new/lists"
grep -E '^(merinde|aside)-[^/]*\.tar\.age$' "$new/first" > "$new/all" || true
while read -r one; do
  wanted "$new/first" "$one" || continue
  echo "$one" >> "$new/wanted"
  ! has "$new/first" "${one%.tar.age}.photos" || echo "${one%.tar.age}.photos" >> "$new/lists"
done < "$new/all"
copy "$new/lists" "$from" "$new/backups"

# Also what an older backup here misses, if the server still has it.
lists "$to" "$new/backups" | sort -u > "$new/named"
photos_here | comm -23 "$new/named" - > "$new/photos"
copy "$new/photos" "$from/photos" "$to/photos"

photos_here > "$new/here"
: > "$new/complete"
: > "$new/copied"
while read -r one; do
  list=$new/backups/${one%.tar.age}.photos
  if has "$new/first" "${one%.tar.age}.photos"; then
    { [ -e "$list" ] && [ -z "$(sort "$list" | comm -23 - "$new/here")" ]; } || continue
  fi
  echo "$one" >> "$new/complete"
done < "$new/wanted"
copy "$new/complete" "$from" "$new/backups"
while read -r one; do
  [ -s "$new/backups/$one" ] || continue
  [ ! -e "$new/backups/${one%.tar.age}.photos" ] || mv "$new/backups/${one%.tar.age}.photos" "$to/"
  mv "$new/backups/$one" "$to/"
  echo "$one" >> "$new/copied"
done < "$new/complete"
delete_old # again: the server can still have old ones

# Only what the server has deleted meanwhile may be missing.
look > "$new/last" || not_copied "$no_answer"
while read -r one; do
  if has "$new/last" "$one" && ! has "$new/copied" "$one"; then
    not_copied "$one, or some of its photos. Run this again. If it stays so, run on the server: sudo merinde backup"
  fi
done < "$new/wanted"

newest=$(backups_here merinde | tail -n 1)
if [ -z "$newest" ]; then
  echo "THE SERVER HAS NO BACKUPS. On the server, run: sudo merinde backup" >&2
  exit 1
fi
[ "$(head -c 21 "$newest")" = "age-encryption.org/v1" ] || { echo "$newest isn't a backup" >&2; exit 1; }
if [ -n "$(find "$newest" -mmin +2160)" ]; then
  echo "THE NEWEST BACKUP IS TOO OLD: $(basename "$newest"). On the server, run: sudo merinde status" >&2
  exit 1
fi

# The lists without a backup, then the photos on no list.
for one in "$to"/*.photos; do
  [ -e "${one%.photos}.tar.age" ] || rm -f "$one"
done
lists "$to" | sort -u > "$new/named"
photos_here > "$new/here"
comm -13 "$new/named" "$new/here" | while read -r one; do
  rm -f "$to/photos/$one"
done
gone=$(comm -23 "$new/named" "$new/here" | wc -l | tr -d ' ')
[ "$gone" = 0 ] || echo "Note: $gone photos of older backups are neither here nor on the server any more."
echo "All right. The newest is $newest ($(du -h "$newest" | cut -f1 | tr -d ' ')), with $(comm -12 "$new/named" "$new/here" | wc -l | tr -d ' ') photos"
