#!/usr/bin/env bash
# Copies the server's backups to this computer. Run it on your Mac: server/deploy/fetch-backup.sh root@api.example.org
# They stay encrypted. Those older than 90 days are deleted here at every run, but never the two newest.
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
mkdir -p -- "$to/photos"
to=$(CDPATH='' cd -- "$to" && pwd -P) # find doesn't look behind a link

# One at a time. The lock is a link that names the process and when it began, so it is made in one go, and after a crash
# nobody is meant by it.
process() { echo "$1 $(TZ=UTC ps -o lstart= -p "$1" 2>/dev/null || true)"; }
lock=$to/.fetching
if ! ln -s "$(process $$)" "$lock" 2>/dev/null; then
  other=$(readlink "$lock" || true)
  if [ "$other" = "$(process "${other%% *}")" ] && [ "$other" != "${other%% *} " ]; then
    echo "NOT COPIED: another fetch-backup.sh is still at it" >&2
    exit 1
  fi
  rm -f "$lock"
  ln -s "$(process $$)" "$lock"
fi

# Only what has one of our names is ours; everything else in the folder is left alone. That is also what macOS adds on a
# USB stick: "._" and the name.
time='[0-9]{8}[Tt][0-9]{6}[Zz]'
id='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
photo="[0-9a-f]{16}\\.$id\\.$id\\.[0-9]+\\.age"
# files <folder> <pattern> [more for find]: their names
files() { find "$1" -maxdepth 1 -type f "${@:3}" | sed 's|.*/||' | grep -E "^($2)\$" | sort || true; }
new=
trap 'rm -rf "$new" "$lock"' EXIT
# What a crash left: whole backups and half photos.
rm -rf "$to"/.new.*
files "$to/photos" "\\.$photo\\..+" | while read -r one; do
  rm -f "$to/photos/$one"
done
new=$(mktemp -d "$to/.new.XXXXXX") # on the same disk, so what is complete can be moved

not_copied() {
  cat "$new/problems" >&2 2>/dev/null || true
  echo "NOT COPIED: $1" >&2
  exit 1
}
no_answer="the server doesn't answer, or it doesn't know this computer. Try: ssh $server"
again="Run this again. If it stays so, run on the server: sudo merinde backup"
# The backups, their lists and the photos.
# shellcheck disable=SC2029 # our own path
look() { ssh "$server" "ls $from && { ls $from/photos 2>/dev/null || true; }"; }
# copy <file with names> <folder on the server> <folder here>. What isn't there any more is no mistake: the server
# deletes old backups. Whether everything came is looked at afterwards.
copy() {
  [ -s "$1" ] || return 0
  # Not --files-from: with that the Mac's rsync copies nothing at all when one of them is gone.
  rsync --recursive --times --include-from="$1" --exclude='*' "$server:$2/" "$3/" >> "$new/problems" 2>&1 || true
}
has() { grep -qFx -- "$2" "$1"; }
# The names of backups in what it reads, the newest first.
backups() { grep -E "^($1)-$time\.tar\.age$" | sort -r || true; } # merinde | aside | merinde|aside
backups_here() { files "$to" '.*' | backups "$1"; }
is_backup() { [ "$(head -c 21 "$to/$1")" = "age-encryption.org/v1" ]; }
time_of() { sed 's/^[a-z]*-//; s/\..*//' <<< "$1" | tr tz TZ; }
photos_here() { files "$to/photos" "$photo" -size +0; }
list_of() { echo "${1%.tar.age}.photos"; }
lists_in() { files "$1" "(merinde|aside)-$time\.photos"; }
# What the lists in these folders name.
named() {
  local folder one
  for folder in "$@"; do
    lists_in "$folder" | while read -r one; do cat "$folder/$one"; done
  done | sort -u
}
# Not here yet, or without the list that the server has for it.
wanted() { # <what the server has> <backup>
  [ ! -s "$to/$2" ] || { [ ! -e "$to/$(list_of "$2")" ] && has "$1" "$(list_of "$2")"; }
}
# People were told how long what they deleted stays in copies. So this comes before anything that can stop the script.
# But the server may be gone, a file may be damaged, and this computer's clock may be wrong. So the two newest stay
# whatever their age, and what went aside if it is newer still.
delete_old() {
  local one newest=
  : > "$new/keep"
  backups_here merinde > "$new/ours"
  while read -r one; do
    is_backup "$one" || continue
    [ -n "$newest" ] || newest=$(time_of "$one")
    echo "$one" >> "$new/keep"
    [ "$(wc -l < "$new/keep")" -lt 2 ] || break
  done < "$new/ours"
  backups_here aside > "$new/ours"
  while read -r one; do
    is_backup "$one" || continue
    [[ ! $(time_of "$one") > $newest ]] || echo "$one" >> "$new/keep"
    break
  done < "$new/ours"
  backups_here 'merinde|aside' > "$new/ours"
  while read -r one; do
    has "$new/keep" "$one" || find "$to/$one" -mmin +129600 -delete
  done < "$new/ours"
}

delete_old
look > "$new/first" || not_copied "$no_answer"
mkdir "$new/backups"
: > "$new/wanted"
: > "$new/lists"
backups 'merinde|aside' < "$new/first" > "$new/all"
while read -r one; do
  wanted "$new/first" "$one" || continue
  echo "$one" >> "$new/wanted"
  ! has "$new/first" "$(list_of "$one")" || list_of "$one" >> "$new/lists"
done < "$new/all"
copy "$new/lists" "$from" "$new/backups"

# Also what an older backup here misses, if the server still has it.
named "$to" "$new/backups" > "$new/named"
photos_here | comm -23 "$new/named" - > "$new/photos"
copy "$new/photos" "$from/photos" "$to/photos"

photos_here > "$new/here"
: > "$new/complete"
: > "$new/copied"
while read -r one; do
  list=$new/backups/$(list_of "$one")
  if has "$new/first" "$(list_of "$one")"; then
    { [ -e "$list" ] && [ -z "$(sort "$list" | comm -23 - "$new/here")" ]; } || continue
  fi
  echo "$one" >> "$new/complete"
done < "$new/wanted"
copy "$new/complete" "$from" "$new/backups"
while read -r one; do
  [ -s "$new/backups/$one" ] || continue
  [ ! -e "$new/backups/$(list_of "$one")" ] || mv "$new/backups/$(list_of "$one")" "$to/"
  mv "$new/backups/$one" "$to/"
  echo "$one" >> "$new/copied"
done < "$new/complete"
delete_old # again: the server can still have old ones

# Only what the server has deleted meanwhile may be missing.
look > "$new/last" || not_copied "$no_answer"
while read -r one; do
  if has "$new/last" "$one" && ! has "$new/copied" "$one"; then
    not_copied "$one, or some of its photos. $again"
  fi
done < "$new/wanted"

newest=$(backups_here merinde | sed 1q)
if [ -z "$newest" ]; then
  echo "THE SERVER HAS NO BACKUPS. On the server, run: sudo merinde backup" >&2
  exit 1
fi
is_backup "$newest" || { echo "$to/$newest isn't a backup. Delete it, and run this again" >&2; exit 1; }
if [ -n "$(find "$to/$newest" -mmin +2160)" ]; then
  echo "THE NEWEST BACKUP IS TOO OLD: $newest. On the server, run: sudo merinde status" >&2
  exit 1
fi

# The lists without a backup.
lists_in "$to" | while read -r one; do
  [ -e "$to/${one%.photos}.tar.age" ] || rm -f "$to/$one"
done
named "$to" > "$new/named"
photos_here > "$new/here"
comm -23 "$new/named" "$new/here" > "$new/gone"
: > "$new/needed"
[ ! -e "$to/$(list_of "$newest")" ] || cat "$to/$(list_of "$newest")" > "$new/needed"
sort -u "$new/needed" "$new/last" | comm -12 "$new/gone" - > "$new/photos"
[ ! -s "$new/photos" ] || not_copied "$(wc -l < "$new/photos" | tr -d ' ') photos. $again"
[ ! -s "$new/gone" ] || echo "Note: $(wc -l < "$new/gone" | tr -d ' ') photos of older backups are neither here nor on the server any more."

# The photos on no list. When a list got lost here, and the server doesn't have that backup any more to compare, nobody
# can say which ones it needs.
unlisted=
backups_here 'merinde|aside' > "$new/ours"
while read -r one; do
  [ -e "$to/$(list_of "$one")" ] || has "$new/last" "$one" || unlisted=$one
done < "$new/ours"
if [ -n "$unlisted" ]; then
  echo "Note: there is no list of the photos of $unlisted, so no photos were deleted here."
else
  comm -13 "$new/named" "$new/here" | while read -r one; do
    rm -f "$to/photos/$one"
  done
fi
echo "All right. The newest is $to/$newest ($(du -h "$to/$newest" | cut -f1 | tr -d ' ')), with $(comm -12 "$new/named" "$new/here" | wc -l | tr -d ' ') photos"
