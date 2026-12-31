#!/usr/bin/env bash
# Tries server/deploy/fetch-backup.sh on this computer, with its own bash and rsync, and a folder in place of the
# server: only SSH is missing. Part of scripts/check-deploy.sh; takes seconds.
# shellcheck disable=SC2016 # the stand-in for ssh evaluates it
set -euo pipefail
script=$(cd "$(dirname "$0")/.." && pwd)/fetch-backup.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export SERVER=$work/server
mac="$work/Merinde backups"
mkdir "$work/bin"
cat > "$work/bin/ssh" <<'FAKE'
#!/bin/bash
# Does $DO just before call number $AT. rsync calls it too.
while [[ $1 == -* ]]; do case $1 in -l) shift 2 ;; *) shift ;; esac; done
shift
calls=$(($(cat "$SERVER.calls") + 1))
echo $calls > "$SERVER.calls"
[ "$calls" != "${AT:-}" ] || eval "$DO"
command=$*
exec /bin/sh -c "${command//\/var\/backups\/merinde/$SERVER}"
FAKE
chmod +x "$work/bin/ssh"
export PATH=$work/bin:$PATH

passed=0
same() { # <what> <got> <wanted>
  if [ "$2" != "$3" ]; then
    printf 'FAILED: %s\n  got:    %s\n  wanted: %s\n' "$1" "$2" "$3" >&2
    cat "$work/out" >&2
    exit 1
  fi
  passed=$((passed + 1))
}
says() { same "$1" "$(grep -cF -- "$2" "$work/out" || true)" 1; }
fetch() { # says whether it worked
  echo 0 > "$SERVER.calls"
  if /bin/bash "$script" root@api.example.test "$mac" > "$work/out" 2>&1; then echo yes; else echo no; fi
}
# Backups have a number here: b 7 is merinde-20260107T000000Z.
b() { printf 'merinde-202601%02dT000000Z' "$1"; }
a() { printf 'aside-202601%02dt000000z' "$1"; }
# Photos have a letter: p a is the name of the copy of photo a.
p() { printf '0123456789abcdef.aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa.00000000-0000-0000-0000-%012d.100.age' "'$1"; }
header="age-encryption.org/v1"
# put <folder> <backup> [photo...]: "none" is a backup from before there were photos
put() {
  local to=$1 name=$2 one
  shift 2
  mkdir -p "$to/photos"
  printf '%s\n%s\n' "$header" "$name" > "$to/$name.tar.age"
  [ "${1:-}" != none ] || return 0
  : > "$to/$name.photos"
  for one in "$@"; do
    p "$one" >> "$to/$name.photos"
    echo >> "$to/$name.photos"
    echo "picture $one" > "$to/photos/$(p "$one")"
  done
}
aged() { # <days> <file...>: as the clock says, on a Mac or elsewhere
  local when
  when=$(date -v "-$1d" +%Y%m%d%H%M 2>/dev/null || date --date "$1 days ago" +%Y%m%d%H%M)
  shift
  touch -t "$when" "$@"
}
start() { rm -rf "$SERVER" "$mac"; mkdir -p "$SERVER/photos" "$mac/photos"; unset AT DO; }
gone() { export AT=1 DO='exit 255'; } # the server doesn't answer
here() { (cd "$mac" && find . -maxdepth 1 -name '*.age' | sed 's|./||; s/\.tar\.age//' | sort | paste -s -d ' ' -); }
photos() { (cd "$mac/photos" && ls | sed 's/.*-0*\([0-9]*\)\.100\.age$/\1/' | awk '{ printf "%s%c", (NR > 1 ? " " : ""), $1 + 0 }'); }

# --- Copying ---
start
put "$SERVER" "$(b 1)" none
put "$SERVER" "$(b 2)" a b
put "$SERVER" "$(a 3)" b c
same "it works" "$(fetch)" yes
same "all backups come" "$(here)" "$(a 3) $(b 1) $(b 2)"
same "with their photos, each once" "$(photos)" "a b c"
same "nothing else is left" "$(ls -A "$mac" | grep -c '^\.' || true)" 0

put "$SERVER" "$(b 4)" d
export AT=2 DO='rm "$SERVER"/merinde-20260104* "$SERVER"/photos/*'"$(p d)"
put "$SERVER" "$(b 5)" e
same "one goes on the server after the first look: no mistake" "$(fetch)" yes
same "  the others come" "$(here)" "$(a 3) $(b 1) $(b 2) $(b 5)"
export AT=3 DO='rm "$SERVER"/merinde-20260106* "$SERVER"/photos/*'"$(p f)"
put "$SERVER" "$(b 6)" f
put "$SERVER" "$(b 7)" g
same "after its list came: no mistake either" "$(fetch) $(here)" "yes $(a 3) $(b 1) $(b 2) $(b 5) $(b 7)"
unset AT DO
put "$SERVER" "$(b 8)" h
rm "$SERVER/photos/$(p h)"
same "the backup is there without its photo: that is one" "$(fetch)" no
says "  it says so" "NOT COPIED: $(b 8).tar.age, or some of its photos"
same "  the backup isn't taken for whole" "$(ls "$mac" | grep -c "$(b 8)" || true)" 0

start
put "$SERVER" "$(b 1)" a
export AT=2 DO='exit 255'
same "its list can't be copied: the backup isn't taken for one without photos" "$(fetch) $(here)" "no "
unset AT DO
same "  the next time it comes" "$(fetch) $(here) $(photos)" "yes $(b 1) a"
put "$SERVER" "$(b 2)" a
export AT=4 DO='exit 255' # look, list, backup, look
same "the server goes away before the last look" "$(fetch)" no
says "  it says so" "NOT COPIED: the server doesn't answer"
unset AT DO
echo garbage > "$SERVER/$(b 3).tar.age"
same "the newest one isn't a backup" "$(fetch)" no
says "  it says so" "isn't a backup"

# --- Photos that are missing here ---
start
put "$SERVER" "$(b 1)" a b
same "fetched" "$(fetch)" yes
: > "$mac/photos/$(p a)"
rm "$mac/photos/$(p b)"
same "an empty one and a missing one come again" "$(fetch) $(cat "$mac/photos/$(p a)" "$mac/photos/$(p b)" | paste -s -d ' ' -)" "yes picture a picture b"
rm "$mac/photos/$(p b)"
export AT=2 DO='exit 255' # the photos' rsync
same "one of the newest backup is missing and can't be copied" "$(fetch)" no
says "  it says so" "NOT COPIED: 1 photos"
unset AT DO
rm "$SERVER/photos/$(p b)"
same "nor is it all right when the server lost it too" "$(fetch)" no
put "$SERVER" "$(b 2)" c
same "for an older backup it is a note" "$(fetch)" yes
says "  it says so" "Note: 1 photos of older backups"
echo "picture b" > "$SERVER/photos/$(p b)"
export AT=2 DO='exit 255'
same "but not while the server still has it" "$(fetch)" no

# --- Old copies ---
start
for n in 1 2 3 4; do put "$mac" "$(b $n)" "$n"; done
put "$mac" "$(a 2)"
put "$mac" "$(a 5)"
echo mine > "$mac/merinde-keep.tar.age"
aged 100 "$mac"/*.tar.age
gone
same "the server is gone" "$(fetch)" no
same "the two newest stay, what went aside later, and what isn't ours" "$(here)" "$(a 5) $(b 3) $(b 4) merinde-keep"
start
for n in 1 2 3; do put "$mac" "$(b $n)"; done
echo garbage > "$mac/$(b 4).tar.age"
aged 100 "$mac"/*.tar.age
gone
same "a damaged one doesn't take the place of a good one" "$(fetch) $(here)" "no $(b 2) $(b 3)"
start
put "$mac" "$(b 1)"; put "$mac" "$(b 2)"; put "$mac" "$(a 4)"
echo garbage > "$mac/$(a 5).tar.age"
aged 100 "$mac"/*.tar.age
gone
same "nor a damaged one of what went aside" "$(fetch) $(here)" "no $(a 4) $(b 1) $(b 2)"
start
put "$mac" "$(b 1)"; put "$mac" "$(b 2)"; put "$mac" "$(b 3)"; put "$mac" "$(a 2)"
aged 89 "$mac/$(b 1).tar.age"
aged 91 "$mac/$(a 2).tar.age"
gone
same "91 days go, 89 stay" "$(fetch) $(here)" "no $(b 1) $(b 2) $(b 3)"
start
put "$mac" "$(a 1)"; put "$mac" "$(a 2)"
aged 100 "$mac"/*.tar.age
gone
same "nothing but what went aside: the newest stays" "$(fetch) $(here)" "no $(a 2)"
start
put "$SERVER" "$(a 1)" x
put "$SERVER" "$(b 1)" x
put "$SERVER" "$(b 2)"
put "$SERVER" "$(b 3)"
aged 100 "$SERVER/$(a 1).tar.age" "$SERVER/$(b 1).tar.age"
same "one that is old on the server doesn't stay here" "$(fetch) $(here) $(photos)" "yes $(b 2) $(b 3) "
aged 5 "$SERVER"/*.tar.age "$mac"/*.tar.age
aged 100 "$SERVER/$(a 1).tar.age" "$SERVER/$(b 1).tar.age"
same "nor when it stops because the newest is too old" "$(fetch) $(here)" "no $(b 2) $(b 3)"
says "  which it says" "THE NEWEST BACKUP IS TOO OLD"

# --- Photos nobody needs ---
start
put "$SERVER" "$(b 1)" a b
put "$SERVER" "$(b 2)" b
put "$SERVER" "$(b 3)" b
same "fetched" "$(fetch) $(photos)" "yes a b"
rm "$SERVER/$(b 1)".* "$SERVER/photos/$(p a)"
same "a photo stays as long as a backup here needs it" "$(fetch) $(photos)" "yes a b"
mv "$mac/$(b 1).photos" "$work/list"
same "its list got lost: no photo is deleted" "$(fetch) $(photos)" "yes a b"
says "  it says so" "there is no list of the photos of $(b 1).tar.age"
mv "$work/list" "$mac/$(b 1).photos"
aged 91 "$mac/$(b 1).tar.age"
same "then it goes with it" "$(fetch) $(photos)" "yes b"
rm "$mac/$(b 3).photos"
same "a list the server still has comes again" "$(fetch) $(ls "$mac/$(b 3).photos" | wc -l | tr -d ' ')" "yes 1"

start
put "$SERVER" "$(b 1)" none
put "$SERVER" "$(b 2)" a b
same "fetched" "$(fetch) $(photos)" "yes a b"
put "$SERVER" "$(b 2)" a
cp "$SERVER/$(b 2).photos" "$mac/"
echo other > "$SERVER/photos/$(p a)"
same "one from before photos has no list on the server either: nothing got lost" "$(fetch) $(photos)" "yes a"
same "  a photo that is here never changes" "$(cat "$mac/photos/$(p a)")" "picture a"

# --- What isn't ours ---
echo mine > "$mac/Family.photos"
mkdir "$mac/Trip.photos"
echo mine > "$mac/photos/mine.age"
: > "$mac/photos/empty.age"
# What macOS adds on a USB stick, without a line end. It sorts before the lists.
for one in "$mac"/merinde-* "$mac"/photos/0*; do printf 'Mac OS X\001' > "${one%/*}/._${one##*/}"; done
same "with other files in the folder it works" "$(fetch) $(ls -d "$mac/Family.photos" "$mac/Trip.photos" "$mac/photos/mine.age" "$mac/photos/empty.age" | wc -l | tr -d ' ')" "yes 4"
says "  the photos are counted right" "with 1 photos"
rm "$mac/photos/$(p a)" "$SERVER/photos/$(p a)"
same "  a missing one is still noticed" "$(fetch)" no
says "    it says so" "NOT COPIED: 1 photos"
start
put "$SERVER" "$(b 1)" a
put "$SERVER" "$(b 2)" a b
same "fetched" "$(fetch)" yes

# --- Crashes, two at once, a link ---
mkdir "$mac/.new.crash"
echo half > "$mac/photos/.$(p b).Xy12"
ln -s 99999999 "$mac/.fetching"
same "what a crash left is no hindrance" "$(fetch)" yes
ln -s "$$ Thu Jan  1 00:00:00 2026" "$mac/.fetching"
same "nor is a process that has the same number now" "$(fetch)" yes
same "  and goes" "$(find "$mac" -name '.*' | wc -l | tr -d ' ')" 0
cp "$script" "$work/another name.sh"
export AT=1 DO='/bin/bash "'"$work/another name.sh"'" root@api.example.test "'"$mac"'" > "$SERVER.second" 2>&1; echo $? >> "$SERVER.second"'
same "a second one at the same time" "$(fetch)" yes
same "  stops at once" "$(paste -s -d ' ' - < "$SERVER.second")" "NOT COPIED: another fetch-backup.sh is still at it 1"
unset AT DO
mv "$mac" "$work/elsewhere"
ln -s "$work/elsewhere" "$mac"
same "the folder may be a link" "$(fetch)" yes
rm "$mac"

echo "fetch-backup: all $passed checks passed ($(rsync --version 2>&1 | sed 1q))"
