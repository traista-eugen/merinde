#!/usr/bin/env bash
# Tries server/deploy for real: installs it on a made-up Ubuntu server in Docker, with names and a certificate
# authority of its own, then uses it, updates it, breaks it at every step, and restores it. Needs Docker, Go, Node and
# the internet. Run it after changing server/deploy, server/Dockerfile or internal/https.
# Usage: scripts/check-deploy.sh [--keep] [part...]
#   No part depends on another: each has servers of its own. All of them if none is named, two at a time.
#     install   installing, the admin website, ports, backups and their key
#     update    good and bad versions, and going back while something else is broken
#     cuts      an update that is cut off at every step
#     used      a new version that was used for a day and then doesn't start
#     disk      a full disk, and a git checkout that is cut off
#     restore   a restore that is cut off at every step, and backups that don't work
#     moving    a new server for an old one
#   --keep    leave the made-up servers of one part running afterwards, to look around
# shellcheck disable=SC2016 # much here is text for another shell
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

keep=false
if [ "${1:-}" = --keep ]; then keep=true; shift; fi
if [ $# -ne 1 ]; then
  started=$(date +%s)
  # Longest first. What a part says is shown when it ends.
  [ $# -gt 0 ] || set -- moving cuts restore update used disk install
  # shellcheck disable=SC2016
  printf '%s\n' "$@" | xargs -P 2 -I '{}' bash -c '
    log=$(mktemp); result=0
    "$0" "$1" > "$log" 2>&1 || result=1
    cat "$log"; rm -f "$log"; exit $result' "$0" '{}' || { echo "deploy: FAILED, see above" >&2; exit 1; }
  echo "deploy: $# parts passed in $((($(date +%s) - started) / 60)) minutes"
  exit
fi
part=$1
case $part in
  install) NET=213 ;;
  update) NET=214 ;;
  cuts) NET=215 ;;
  used) NET=216 ;;
  disk) NET=217 ;;
  restore) NET=218 ;;
  moving) NET=219 ;;
  *) echo "usage: $0 [--keep] [install|update|cuts|used|disk|restore|moving]" >&2; exit 2 ;;
esac
export NET

work=$(mktemp -d)
export ORIGIN=$work/origin
mkdir "$ORIGIN"
lab() { docker compose --progress quiet --project-name "merinde-check-deploy-$part" --file server/deploy/tests/compose.yaml --profile later "$@"; }
# shellcheck disable=SC2329 # the trap calls it
cleanup() {
  if $keep; then
    echo "still running: docker compose -p merinde-check-deploy-$part ps    (source: $work)"
  else
    lab down --volumes --timeout 1 >/dev/null 2>&1 || true
    rm -rf "$work"
  fi
}
trap cleanup EXIT
lab down --volumes --timeout 1 >/dev/null 2>&1 || true

title() { printf '\n== %s\n' "$*"; }
passed=0
# same <what> <got> <wanted>
same() {
  if [ "$2" != "$3" ]; then
    printf 'FAILED: %s\n  got:    %s\n  wanted: %s\n' "$1" "$2" "$3" >&2
    exit 1
  fi
  passed=$((passed + 1))
  echo "ok  $1"
}
# has <what> <file> <text>, hasnt <what> <file> <text>
found() { if grep -qF -- "$2" "$1"; then echo yes; else echo no; fi; }
has() {
  [ "$(found "$2" "$3")" = yes ] || tail -n 30 "$2" >&2
  same "$1" "$(found "$2" "$3")" yes
}
hasnt() { same "$1" "$(found "$2" "$3")" no; }

on() { local where=$1; shift; lab exec -T "$where" "$@" < /dev/null; }
merinde() { on "$server" merinde "$@"; }
# must <command...>: shows what it said when it fails
must() { "$@" > "$work/out" 2>&1 || { tail -n 40 "$work/out"; echo "FAILED: $*" >&2; exit 1; }; }
# fails <command...>: runs it, keeps its output in $work/out, and says whether it failed
fails() { if "$@" > "$work/out" 2>&1; then echo no; else echo yes; fi; }

# --- The source a server gets: this checkout, plus the made-up authority and AI provider ---

# publish <message> [command]: the command changes the copy first
publish() {
  local tree=$work/tree
  rm -rf "$tree"
  git clone --quiet "$ORIGIN/merinde.git" "$tree" 2>/dev/null
  rm -rf "$tree/server"
  mkdir "$tree/server"
  tar --create --file - --exclude .env --directory server . | tar --extract --file - --directory "$tree/server"
  cp "$work/authority.pem" "$tree/server/deploy/authority.pem"
  (
    cd "$tree"
    node -e '
      const fs = require("fs"), file = "server/deploy/compose.yaml";
      let text = fs.readFileSync(file, "utf8");
      for (const [after, add] of [
        ["      MERINDE_BACKUPS: /backups\n", "      SSL_CERT_FILE: /authority.pem\n      MERINDE_FAKE_AI_URL: http://127.0.0.1:8099\n"],
        ["      - /var/backups/merinde:/backups:ro\n", "      - ./authority.pem:/authority.pem:ro\n"],
      ]) {
        if (!text.includes(after)) throw new Error("compose.yaml changed: " + after);
        text = text.replace(after, after + add);
      }
      fs.writeFileSync(file, text);'
    [ -z "${2:-}" ] || eval "$2"
    git add --all
    git -c user.name=Test -c user.email=test@example.test commit --quiet --allow-empty --message "$1"
    git push --quiet origin HEAD:main
  )
}

# begin <server>: an empty one with the source on it
begin() {
  server=$1
  lab up --detach "$server"
  for _ in $(seq 60); do
    [ "$(on "$server" systemctl is-system-running 2>/dev/null || true)" != running ] || break
    sleep 1
  done
  if [ "$part" = disk ]; then
    # Everything of ours on a small disk of its own. Docker's images are elsewhere.
    on "$server" sh -c 'truncate --size 700M /var/lib/docker/small.img && mkfs.ext4 -q -m 0 /var/lib/docker/small.img &&
      mkdir /small && mount -o loop /var/lib/docker/small.img /small && mkdir -p /small/opt /small/data /var/lib/merinde &&
      mount --bind /small/opt /opt && mount --bind /small/data /var/lib/merinde'
  fi
  # As on a real one. Docker lowers it for its containers.
  on "$server" sysctl --quiet --write net.ipv4.ip_unprivileged_port_start=1024
  on "$server" sh -c '
    mkdir -p /etc/merinde && echo MERINDE_ACME_URL=https://pebble:14000/dir > /etc/merinde/settings
    git config --system safe.directory "*"
    git clone --quiet file:///origin/merinde.git /opt/merinde
    systemd-run --quiet --unit fakeai /origin/fakeai -listen 127.0.0.1:8099 -wait 0s'
}
names="api.merinde.test admin.merinde.test"
command=/opt/merinde/server/deploy/merinde
# install <how>: with the answers of install.exp; sets the two keys
install() {
  # shellcheck disable=SC2086
  must on "$server" expect /origin/install.exp "$1" $command install $names
  backup_key=$(tr -d '\r' < "$work/out" | sed -n 's/^Backup key: *//p')
  master_key=$(tr -d '\r' < "$work/out" | sed -n 's/^Master key: *//p')
}
# at <function:command> <what> <merinde's arguments...>: does something just before that step
at() {
  local where=$1 what=$2
  shift 2
  on "$server" rm -f /tmp/did
  on "$server" env BASH_ENV=/origin/hook.sh "AT=$where" "DO=$what" merinde "$@" > "$work/out" 2>&1 || true
  on "$server" test -e /tmp/did || { tail -n 40 "$work/out"; echo "FAILED: it never got to $where" >&2; exit 1; }
  same "  it got to $where" yes yes
}
cut='kill -KILL $$'
in_database() { on "$server" docker exec --user postgres merinde-postgres-1 psql -At --dbname "${2:-merinde}" --command "$1"; }
all_databases() { in_database "select datname from pg_database where datname like 'merinde%' order by 1" postgres | tr '\n' ' '; }
version_of() { on "$server" git -C /opt/merinde log -1 --format=%s; }

# --- Visitors ---

json() { node -e 'let v = JSON.parse(require("fs").readFileSync(0)); for (const k of process.argv[1].split(".")) v = v?.[k]; console.log(v ?? "")' "$1"; }
# ask <visitor> <curl arguments...>
ask() { local who=$1; shift; on "$who" curl --silent --show-error --max-time 60 --cacert /root.pem "$@"; }
trust() { on "$1" sh -c 'curl --silent --insecure https://pebble:15000/roots/0 > /root.pem'; }
password="a made-up password"
sign_in() { ask "$1" https://api.merinde.test/v1/auth/sign-in --data "{\"email\":\"$2@example.test\",\"password\":\"$3\"}" "${@:4}"; }
code_of() { "$@" --output /dev/null --write-out '%{http_code}'; }
api() { local token=$1 path=$2; shift 2; ask ana --header "Authorization: Bearer $token" "https://api.merinde.test$path" "$@"; }

# The admin website, as its page uses it.
site() {
  ask ana "https://admin.merinde.test/api/$1" --header 'Origin: https://admin.merinde.test' \
    --header 'Content-Type: application/json' --cookie /cookies --cookie-jar /cookies --data "$2"
}
last_step=0
app_code() { # what the authenticator app shows; each code works once
  local step=$(($(date +%s) / 30))
  [ "$step" -gt "$last_step" ] || step=$((last_step + 1))
  last_step=$step
  shown=$(node -e '
    const [secret, step] = process.argv.slice(1), bits = [...secret.replace(/=+$/, "")]
      .map((c) => "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".indexOf(c).toString(2).padStart(5, "0")).join("");
    const key = Buffer.from(bits.match(/.{8}/g).map((b) => parseInt(b, 2)));
    const at = Buffer.alloc(8); at.writeBigUInt64BE(BigInt(step));
    const sum = require("crypto").createHmac("sha1", key).update(at).digest();
    console.log(String((sum.readUInt32BE(sum[19] & 15) & 0x7fffffff) % 1e6).padStart(6, "0"));' "$1" "$step")
}
# shellcheck disable=SC2120 # code_of adds some
shopping() {
  api "$token" /v1/ai/list --data "{\"request_id\":\"$(uuidgen | tr '[:upper:]' '[:lower:]')\",\"today\":\"$(date +%F)\",\"text\":\"lapte\"}" "$@"
}

home() { api "$token" /v1/household | json name; }
call_home() { api "$token" /v1/household --request PATCH --data "{\"name\":\"$1\"}" >/dev/null; }

# Photos have numbers here.
photo_id() { printf '00000000-0000-4000-8000-%012d' "$1"; }
send_photo() { code_of api "$token" "/v1/photos?kind=recipe&id=$(photo_id "$1")" --data-binary @/photo.jpg; }
delete_photo() { api "$token" "/v1/photos/$(photo_id "$1")" --request DELETE; }
# opens_photo <number>: "200 200" for the picture and its small copy, "404 404" when it is gone
opens_photo() { echo "$(code_of api "$token" "/v1/photos/$(photo_id "$1")") $(code_of api "$token" "/v1/photos/$(photo_id "$1")?size=small")"; }
# Which photos have files in the program's folder, and which copies are next to the backups. Each number once.
pictures() { on "$server" sh -c 'ls /var/lib/merinde/photos/*/ 2>/dev/null' | sed -n 's/.*-0*\([0-9]*\)\.jpg$/\1/p' | sort -u | paste -s -d ' ' -; }
copies() { on "$server" sh -c 'ls /var/backups/merinde/photos 2>/dev/null' | sed -n 's/.*-0*\([0-9]*\)\.[0-9]*\.age$/\1/p' | sort -u | paste -s -d ' ' -; }
# listed <backup>: the photos it needs
listed() { on "$server" cat "${1%.tar.age}.photos" | sed -n 's/.*-0*\([0-9]*\)\.[0-9]*\.age$/\1/p' | sort -u | paste -s -d ' ' -; }
# Sent two days ago, so files without a row may go.
pictures_are_old() { on "$server" find /var/lib/merinde/photos -type f -exec touch --date '2 days ago' {} +; }
photos= # the numbers all_right looks for

# people: two accounts, a household, an admin and a saved AI key
people() {
  local name
  for name in ana bogdan; do
    lab exec -T "$server" merinde user add "$name@example.test" <<< "$password" >/dev/null
  done
  merinde admin add ana@example.test >/dev/null
  token=$(sign_in ana ana "$password" | json token)
  api "$token" /v1/household --data '{"name":"Acasă"}' >/dev/null
  same "a signed-in phone reads its household" "$(home)" "Acasă"
  set_up_admin
  same "the AI works with the saved key" "$(code_of shopping)" 200
  if [ "$part" = disk ]; then
    # Of 700 MB there are never 3 GB free.
    same "a nearly full disk takes no photo" "$(send_photo 1)" 507
    has "the admin website says so" "$work/state" '"no_photos":true'
    merinde status > "$work/status"
    has "so does status" "$work/status" "PROBLEM: less than 3 GB of the disk is free, so the app takes no new photos"
  else
    same "a photo is taken" "$(send_photo 1)" 200
    photos=1
  fi
}
set_up_admin() {
  secret=$(site sign-in "{\"email\":\"ana@example.test\",\"password\":\"$password\",\"code\":\"\"}" | json setup.secret)
  last_step=0
  app_code "$secret"
  site code "{\"code\":\"$shown\"}" >/dev/null
  site settings '{"action":"save_key","provider":"anthropic","key":"sk-ant-test-0123456789abcdefWXYZ"}' > "$work/state"
  has "the admin website saves an AI key" "$work/state" '"last4":"WXYZ"'
}
# all_right <what> <household's name>: the program runs on that data, and nothing is left over
all_right() {
  local number
  merinde status 2>&1 | { [ "$part" = disk ] && grep -v 'takes no new photos' || cat; } > "$work/status" || true
  hasnt "$1: status finds no problem" "$work/status" PROBLEM
  same "$1: with the right data" "$(home)" "$2"
  for number in $photos; do
    same "$1: with photo $number" "$(opens_photo "$number")" "200 200"
  done
  same "$1: nothing is left over" "$(all_databases)$(on "$server" sh -c 'ls -d /var/lib/merinde/change* /var/lib/merinde/checkout* /var/lib/merinde/work.* /var/backups/merinde/*.part /var/backups/merinde/photos/*.part 2>/dev/null' || true)" "merinde "
}
# opens <key> <file on the server> <text>: whether the key opens the backup, and the text is in it
opens() {
  on "$server" bash -c 'age --decrypt --identity <(echo "$1") "$2" 2>/dev/null | tar --extract --to-stdout ./database.dump 2>/dev/null \
    | docker exec --interactive --user postgres merinde-postgres-1 pg_restore --file=- 2>/dev/null | grep --quiet --fixed-strings -- "$3" && echo yes || echo no' \
    - "$1" "$2" "$3"
}
newest() { on "$server" sh -c "ls /var/backups/merinde/$1-*.tar.age 2>/dev/null | tail -n 1"; }

title "$part: preparing"
git init --quiet --bare --initial-branch main "$ORIGIN/merinde.git"
arch=$(docker version --format '{{.Server.Arch}}')
(cd server && CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build -o "$ORIGIN/fakeai" ./cmd/fakeai)
cp server/deploy/tests/hook.sh server/deploy/tests/*.exp server/deploy/tests/busy.pl "$ORIGIN/"
cat > "$work/photo.go" <<'GO'
package main

import ("image"; "image/jpeg"; "os")

func main() { jpeg.Encode(os.Stdout, image.NewGray(image.Rect(0, 0, 800, 600)), nil) }
GO
go run "$work/photo.go" > "$work/photo.jpg"
lab build one ana
lab up --detach authority
lab cp authority:/test/certs/pebble.minica.pem "$work/authority.pem"
publish "The first version"
begin one
lab up --detach ana bogdan
lab cp "$work/photo.jpg" ana:/photo.jpg
trust ana
trust bogdan

# --- Using it ---

part_install() {
  title "Fetching backups with this computer's own rsync"
  server/deploy/tests/fetch.sh
  title "Installing, with everything in the way"
  same "a name with https:// is refused" "$(fails on one $command install https://api.merinde.test admin.merinde.test)" yes
  # SSH on another port, as systemd sets it. sshd's own settings still say 22.
  on one systemctl stop ssh.socket ssh.service
  # shellcheck disable=SC2086
  same "without a port for SSH it stops" "$(fails on one $command install $names)" yes
  has "and says why" "$work/out" "would lock you out"
  same "the firewall is still off" "$(on one ufw status)" "Status: inactive"
  on one sh -c 'mkdir -p /etc/systemd/system/ssh.socket.d
    printf "[Socket]\nListenStream=\nListenStream=0.0.0.0:2222\nListenStream=[::]:2222\n" > /etc/systemd/system/ssh.socket.d/port.conf
    systemctl daemon-reload && systemctl start ssh.socket
    apt-get purge -y -qq age >/dev/null 2>&1'
  # What Ubuntu does in a new server's first minutes.
  on one systemd-run --quiet --unit busy perl /origin/busy.pl
  install hang-up
  has "it waited for Ubuntu's own updates" "$work/out" "Trying again in 30 seconds"
  same "a window closed at the key: it isn't used" "$(on one grep -c MERINDE_BACKUP_TO /etc/merinde/settings || true)" 0
  merinde status > "$work/status" || true
  has "and status says so" "$work/status" "PROBLEM: there is no backup key"
  lost=$backup_key
  install confirm
  same "the next install makes another key" "$([ -n "$backup_key" ] && [ "$backup_key" != "$lost" ] && echo yes)" yes
  has "a wrong copy is noticed" "$work/out" "That is another text"
  has "it says that it runs" "$work/out" "Merinde runs."
  has "the entry has a date" "$work/out" "Merinde server, $(on one date +%F)"
  must on one $command install
  hasnt "a third one changes nothing and shows no key" "$work/out" "$master_key"
  same "only root reads the settings" "$(on one stat --format '%a %U' /etc/merinde/settings)" "600 root"
  same "the server doesn't keep the backup key" "$(on one grep -rlF -- "$backup_key" /etc /opt /var/lib/merinde /var/log /root || true)" ""

  title "People and the admin website"
  people
  same "it shows the last backup" "$(json state.server.backup.at < "$work/state" | cut -c1-2)" 20
  same "and both certificates" "$(json state.server.certificates.length < "$work/state")" 2

  title "Names, addresses and ports"
  same "HTTP leads to HTTPS" "$(code_of ask ana http://api.merinde.test/v1/household)" 301
  local version address port open private
  for version in -4 -6; do
    for _ in $(seq 10); do sign_in ana nobody wrong $version >/dev/null; done
    same "one home's wrong passwords ($version) are counted" "$(code_of sign_in ana nobody wrong $version)" 429
    same "and don't count for another home" "$(code_of sign_in bogdan nobody wrong $version)" 401
  done
  on one systemd-run --quiet --unit stray python3 -m http.server 8000
  for address in $(on ana getent ahosts api.merinde.test | awk '{print $1}' | sort -u); do
    open=
    for port in 21 22 25 53 80 111 443 2222 2375 2376 5432 8000 8080 9000; do
      ! on ana timeout 1 bash -c "</dev/tcp/$address/$port" 2>/dev/null || open="$open $port"
    done
    same "open on $address" "$open" " 80 443 2222"
  done
  merinde logs > "$work/logs"
  on one docker logs merinde-postgres-1 >> "$work/logs" 2>&1
  for private in "10.$NET.0.10" "fd00:$NET" example.test "$password" "$token" sk-ant; do
    hasnt "the logs don't have: ${private:0:20}" "$work/logs" "$private"
  done

  title "Backups"
  on one touch --date '20 days ago' /var/backups/merinde/merinde-20200101T000000Z.tar.age
  on one sh -c 'mkdir /var/lib/merinde/work.old && touch /var/lib/merinde/work.old/database.dump /var/backups/merinde/merinde-1.tar.age.part'
  on one docker stop merinde-postgres-1 >/dev/null # as after a power cut: not there yet
  must on one systemctl start merinde-backup.service
  all_right "the nightly one" "Acasă"
  same "old ones are deleted" "$(on one sh -c 'ls /var/backups/merinde | grep -c 20200101' || true)" 0
  same "it is planned" "$(on one systemctl is-active merinde-backup.timer)" active
  local file
  file=$(newest merinde)
  same "it can't be read" "$(fails on one tar --list --file "$file")" yes
  same "not with another key either" "$(opens "$lost" "$file" ana@example.test)" no
  same "but with the right one" "$(opens "$backup_key" "$file" ana@example.test)" yes
  on ana sh -c 'mkdir -p /root/.ssh && ssh-keygen -q -t ed25519 -N "" -f /root/.ssh/id_ed25519 && printf "StrictHostKeyChecking accept-new\nPort 2222\n" > /root/.ssh/config'
  on ana cat /root/.ssh/id_ed25519.pub > "$work/key.pub"
  lab exec -T one sh -c 'mkdir -p -m 700 /root/.ssh && cat > /root/.ssh/authorized_keys' < "$work/key.pub"
  lab cp server/deploy/fetch-backup.sh ana:/fetch-backup.sh
  lab cp server/deploy/tests/hook.sh ana:/hook.sh
  on one cp "$file" /var/backups/merinde/aside-20260102t000000z.tar.age
  must on ana /fetch-backup.sh root@api.merinde.test /copies
  has "another computer fetches it" "$work/out" "All right."
  same "and what was put aside" "$(on ana sh -c 'ls /copies | grep -c aside-2026')" 1
  on one rm /var/backups/merinde/aside-20260102t000000z.tar.age
  on ana rm /copies/aside-20260102t000000z.tar.age # it has no list, so no photo would ever be deleted there

  title "Photos in the backups"
  fetched() { on ana sh -c "ls /copies/photos" | sed -n 's/.*-0*\([0-9]*\)\.[0-9]*\.age$/\1/p' | paste -s -d ' ' -; }
  stamp() { on one sh -c 'stat --format "%n %i %Y" /var/backups/merinde/photos/*'; }
  local before
  same "the list names it" "$(listed "$file")" 1
  same "it can't be read either" "$(on one sh -c 'head -c 21 /var/backups/merinde/photos/*')" age-encryption.org/v1
  same "and it was fetched" "$(fetched)" 1
  before=$(stamp)
  same "a second one is sent" "$(send_photo 2)" 200
  at 'copy_photos:sync "$BACKUPS/photos/$name.part"*' "$cut" backup
  same "a power cut while it is copied: no new backup" "$(newest merinde)" "$file"
  at 'save:copy_photos' 'age() { [ "${FUNCNAME[1]}" != copy_photos ] && command age "$@"; }' backup
  has "only the photo can't be encrypted: there is no new backup" "$work/out" "there is no new backup"
  same "  that is so" "$(newest merinde)" "$file"
  at 'save:copy_photos' 'free_mb() { echo 1023; }' backup
  has "too little room for another photo: it says so" "$work/out" "1 photos aren't in it"
  has "  and that something is wrong" "$work/out" "not all photos"
  same "  the data is saved all the same" "$(opens "$backup_key" "$(newest merinde)" ana@example.test), $([ "$(newest merinde)" = "$file" ] || echo new)" "yes, new"
  same "  its list has what there is" "$(listed "$(newest merinde)")" 1
  at 'cmd_status:photos_there' 'free_mb() { echo 1023; }' status
  has "  status says so too" "$work/out" "PROBLEM: less than 1 GB of the disk is free"
  at 'save:copy_photos' 'free_mb() { echo 1023; }' update
  has "  an update says that there was none" "$work/out" "No update was made"
  local without
  without=$(newest merinde)
  at 'save:mv "$file.part"*' "$cut" backup
  same "a power cut after the list: no new backup" "$(newest merinde)" "$without"
  must merinde backup
  all_right "the next one works" "Acasă"
  same "it has both" "$(listed "$(newest merinde)")" "1 2"
  same "every list has its backup" "$(on one sh -c 'cd /var/backups/merinde && for f in *.photos; do [ -e "${f%.photos}.tar.age" ] || echo "$f"; done')" ""
  stamp > "$work/stamps"
  has "the first one wasn't copied again" "$work/stamps" "$before"

  delete_photo 1
  photos=2
  same "a deleted one can't be opened" "$(opens_photo 1)" "404 404"
  pictures_are_old
  on one sh -c 'cd /var/lib/merinde/photos/*/ && touch .new-old .new-now && touch --date "2 days ago" .new-old'
  local question
  for question in 'all=$(databases)' 'all=$(photos_now)'; do
    at "forget_photos:$question" 'docker stop merinde-postgres-1 >/dev/null' backup
    same "  no answer: every picture stays" "$(pictures)" "1 2"
  done
  # Whatever says that an older database could come back is enough, each on its own.
  local older
  for older in 'mkdir "$CHANGE"' 'mkdir "$DONE"' 'sql postgres "create database merinde_aside_x"' 'uncopied=1'; do
    at 'cmd_backup:forget_photos' "$older" backup
    same "  $older: every picture stays" "$(pictures)" "1 2"
    on one sh -c 'rm -rf /var/lib/merinde/change*'
    in_database "drop database if exists merinde_aside_x" postgres >/dev/null
  done
  must merinde backup
  all_right "after a new backup" "Acasă"
  same "its picture goes" "$(pictures)" 2
  same "and what was never finished, once it is old" "$(on one sh -c 'cd /var/lib/merinde/photos/*/ && ls -A | grep new')" .new-now
  same "its copy stays while a backup needs it" "$(listed "$file"), $(listed "$(newest merinde)"), $(copies)" "1, 2, 1 2"
  on one sh -c 'touch --date "20 days ago" /var/backups/merinde/merinde-*.tar.age'
  must merinde backup
  same "and then goes too" "$(copies)" 2
  same "with the old lists" "$(on one sh -c 'ls /var/backups/merinde/*.photos | wc -l')" 1

  local other=0123456789abcdef.aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa.00000000-0000-4000-8000-000000000099.1.age
  # One backup is deleted on the server while the other computer is at it, and it has photos nobody else needs.
  on one sh -c 'cd /var/backups/merinde && cp merinde-*.tar.age merinde-20260101T000000Z.tar.age && echo age-encryption.org/v1 > "photos/$1" && echo "$1" > merinde-20260101T000000Z.photos' - $other
  must on ana env BASH_ENV=/hook.sh 'AT=:copy "$new/photos"*' 'DO=ssh root@api.merinde.test "cd /var/backups/merinde && rm merinde-20260101* photos/'$other'"' \
    /fetch-backup.sh root@api.merinde.test /copies
  same "a backup that goes while it is fetched is no mistake" "$(on ana sh -c 'test -e /tmp/did && ls /copies | grep -c 20260101' || true)" 0
  same "the older photo is still there" "$(fetched)" "1 2"
  must merinde backup # the two newest there never go
  must on ana /fetch-backup.sh root@api.merinde.test /copies
  on ana sh -c 'touch --date "100 days ago" "/copies/$(basename '"$file"')"'
  must on ana /fetch-backup.sh root@api.merinde.test /copies
  same "until its last backup goes there" "$(fetched)" 2
  same "the server is gone: fetching fails" "$(fails on ana /fetch-backup.sh root@nobody.merinde.test /copies)" yes

  title "A new backup key"
  local old_key=$backup_key
  same "one nobody confirms isn't used" "$(fails merinde new-key)" yes
  has "and the old one stays" "$work/out" "The backups go on with the key from before"
  must merinde backup
  same "which is true" "$(opens "$old_key" "$(newest merinde)" ana@example.test)" yes
  local stamps
  stamps=$(stamp)
  must on one expect /origin/install.exp confirm merinde new-key
  backup_key=$(tr -d '\r' < "$work/out" | sed -n 's/^Backup key: *//p')
  same "photos aren't copied again for it" "$(stamp)" "$stamps"
  same "opens the new backup" "$(opens "$backup_key" "$(newest merinde)" ana@example.test)" yes
  same "the old one doesn't" "$(opens "$old_key" "$(newest merinde)" ana@example.test)" no
  # With the new key, and without the picture on this server.
  file=$(newest merinde)
  delete_photo 2
  on one sh -c 'rm /var/lib/merinde/photos/*/*.jpg'
  must lab exec -T one merinde restore "$file" <<< "$backup_key"$'\n'
  all_right "restored with the new key" "Acasă"
}

# --- Updating it ---

# next: a new version that works
count=0
next() {
  count=$((count + 1))
  publish "Good $count" "echo '// $count' >> server/cmd/merinde/main.go"
}

# A version that changes the data and then doesn't start.
spoils='
    echo "delete from public.household;" > server/migrations/20991231000000_bad.sql
sed -i.bak "s/^\td, err := db.Open(ctx, c.DatabaseURL)/\tif err := errors.New(\"broken\"); err != nil { return err }; d, err := db.Open(ctx, c.DatabaseURL)/" server/cmd/merinde/main.go
    grep -q broken server/cmd/merinde/main.go; rm server/cmd/merinde/main.go.bak'

part_update() {
  install confirm
  people

  title "From before there were photos"
  on one sh -c 'rm -r /var/lib/merinde/photos /var/backups/merinde/photos /var/backups/merinde/*.photos && sed -i /PHOTO_KEY/d /etc/merinde/settings'
  in_database "drop table public.photo cascade; drop function public.delete_unused_photos;
    delete from migrations.applied where name = '20261231150000_photos.sql'" >/dev/null
  must merinde backup
  same "its backup has none" "$(listed "$(newest merinde)")" ""
  photos=
  next
  must merinde update
  has "a good version is taken" "$work/out" "Updated."
  all_right "a good one" "Acasă"
  same "and takes photos" "$(send_photo 1)" 200
  photos=1

  title "Bad versions"

  publish "Doesn't build" 'echo "not Go" >> server/cmd/merinde/main.go'
  same "one that doesn't build is refused" "$(fails merinde update)" yes
  has "and says so" "$work/out" "with everything as it was"
  same "the old one is back" "$(version_of)" "Good 1"
  all_right "one that doesn't build" "Acasă"

  publish "Spoils the database" "$spoils"
  same "one that spoils the database is refused" "$(fails merinde update)" yes
  same "the old one is back" "$(version_of)" "Good 1"
  all_right "one that spoils the database" "Acasă"
  same "what it made of the data is saved" "$(opens "$backup_key" "$(newest aside)" ana@example.test)" yes

  title "Going back while something else is broken"
  at 'go_back:all=$(databases)*' 'docker stop merinde-postgres-1 >/dev/null' update
  has "Postgres away: it stops" "$work/out" "Nothing was deleted"
  on one docker start merinde-postgres-1 >/dev/null
  sleep 3
  same "  both databases are there" "$(all_databases)" "merinde merinde_before "
  merinde status > "$work/status" 2>&1 || true
  has "  status says what to do" "$work/status" "sudo merinde repair"
  must merinde repair
  all_right "  repair" "Acasă"

  at 'go_back:all=$(databases)*' 'docker restart merinde-postgres-1 >/dev/null' update
  must merinde repair
  all_right "Postgres restarts" "Acasă"

  at 'cmd_update:start' 'systemctl stop docker.socket docker.service; kill -HUP $$' update
  on one systemctl start docker.service
  must merinde repair
  all_right "the server shuts down" "Acasă"

  at 'go_back:sql postgres "begin*' "$cut" update
  must merinde repair
  all_right "a power cut on the way back, before the swap" "Acasă"
  at 'go_back:start' "$cut" update
  must merinde repair
  all_right "a power cut on the way back, after the swap" "Acasă"

  title "Everything unused deleted in between"
  local before
  call_home "A day later"
  next
  before=$(version_of)
  at 'cmd_update:swap_in' "$cut" update
  on one docker system prune --all --force >/dev/null
  must merinde repair
  same "the old version is built again" "$(version_of)" "$before"
  all_right "after docker system prune --all" "A day later"

  title "A Postgres that doesn't start"
  at 'cmd_update:stop_program' 'printf "FROM postgres:17-bookworm\nENTRYPOINT [\"false\"]\n" | docker build --quiet --tag postgres:17-bookworm - >/dev/null' update
  has "it goes back by itself" "$work/out" "so the old one runs again"
  all_right "with the Postgres from before" "A day later"
  same "in the old version" "$(version_of)" "$before"

  title "A closed window"
  at 'cmd_update:swap_in' 'kill -HUP $$' update
  all_right "it goes back by itself" "A day later"
  must merinde update
  all_right "and the next update works" "A day later"
}

part_cuts() {
  install confirm
  people

  title "A power cut at every step"
  local step now=0 before
  for step in 'open_change:mv "$CHANGE.new"*' 'cmd_update:checkout "$new"' 'cmd_update:stop_program' 'cmd_update:sql postgres*' \
    'cmd_update:swap_in' 'cmd_update:start' 'cmd_update:close_change' 'tidy:drop merinde_before'; do
    now=$((now + 1))
    before=$(version_of)
    call_home "Home $now"
    next
    at "$step" "$cut" update
    must merinde repair
    all_right "  repair" "Home $now"
    case $step in
      cmd_update:start | cmd_update:close_change | tidy:*) same "  the new version" "$(version_of)" "Good $count" ;;
      *) same "  the old version" "$(version_of)" "$before" ;;
    esac
  done
}

# taken <port>: something else has it, so a program that needs it can't start
taken() {
  on one systemd-run --quiet --unit taken python3 -c 'import socket, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("0.0.0.0", int(sys.argv[1]))); s.listen(); time.sleep(9999)' "$1"
}
free_again() { on one systemctl stop taken; }

part_used() {
  install confirm
  people

  title "Used for a day after a power cut"
  local file
  next
  at 'cmd_update:close_change' "$cut" update
  call_home "A day later"
  # The server starts again, and the backup it missed runs before the program answers.
  on one systemctl restart docker.service
  at 'settle:all=$(databases)' 'docker stop merinde-postgres-1 >/dev/null' repair
  has "Postgres away: it stops" "$work/out" "Nothing was deleted"

  on one docker stop merinde-merinde-1 merinde-postgres-1 >/dev/null
  taken 5432
  same "a night without Postgres is reported" "$(fails on one systemctl start merinde-backup.service)" yes
  same "  nothing was decided" "$(on one sh -c 'ls /var/lib/merinde/change/back 2>/dev/null' || true)" ""
  free_again
  on one docker stop merinde-merinde-1 >/dev/null
  taken 80
  same "a night without the program too" "$(fails on one systemctl start merinde-backup.service)" yes
  same "  nothing was decided" "$(on one sh -c 'ls /var/lib/merinde/change/back 2>/dev/null' || true)" ""
  same "  both databases are there" "$(all_databases)" "merinde merinde_before "
  same "  that day is in the backup" "$(opens "$backup_key" "$(newest merinde)" "A day later")" yes
  merinde status > "$work/status" 2>&1 || true
  has "  status says what to do" "$work/status" "sudo merinde repair"
  free_again
  # Docker is still trying again and again, and until its next try Compose takes the program for broken.
  on one docker stop merinde-merinde-1 >/dev/null
  must on one systemctl start merinde-backup.service
  all_right "the nightly backup keeps that day" "A day later"
  same "in the new version" "$(version_of)" "Good $count"

  title "Going back all the same"
  next
  at 'cmd_update:close_change' "$cut" update
  call_home "Another day"
  delete_photo 1
  same "a photo is deleted, and another one sent" "$(opens_photo 1), $(send_photo 2)" "404 404, 200"
  pictures_are_old
  # From now on the new version can't start.
  on one sh -c 'docker stop merinde-merinde-1 && image=$(docker inspect --format "{{.Config.Image}}" merinde-merinde-1) &&
    printf "FROM %s\nENTRYPOINT [\"/nothing\"]\n" "$image" | docker build --quiet --tag "$image" -' >/dev/null
  same "nobody to ask: it stays" "$(fails merinde repair)" yes
  same "a night in between too" "$(fails on one systemctl start merinde-backup.service)" yes
  same "  that backup has the new photo" "$(listed "$(newest merinde)")" 2
  same "  and no picture is deleted" "$(pictures)" "1 2"
  same "someone only presses Enter: it stays" "$(fails on one expect /origin/repair.exp "")" yes
  has "  and heard what would be missing" "$work/out" "IS MISSING"
  same "  both databases are there" "$(all_databases)" "merinde merinde_before "
  must on one expect /origin/repair.exp "go back"
  same "someone types it: the data from before is there" "$(home)" "A day later"
  same "  with the photo that was deleted since" "$(opens_photo 1), $(opens_photo 2)" "200 200, 404 404"
  file=$(newest aside)
  same "  what was entered since is saved" "$(opens "$backup_key" "$file" "Another day")" yes
  same "  with its photo" "$(listed "$file")" 2
  merinde status > "$work/status" 2>&1 || true
  has "  status names the file" "$work/status" "$file, which is deleted after $(on one date --date '14 days' +%F)"
  site settings '{"action":"save_key","provider":"anthropic","key":"sk-ant-test-0123456789abcdefWXYZ"}' > "$work/state"
  has "  so does the admin website" "$work/state" "\"aside\":[\"${file##*/}\"]"
  on one touch --date '20 days ago' "$file"
  must merinde backup
  same "  the file stays" "$(newest aside)" "$file"
  must merinde confirm
  has "  until someone confirms" "$work/out" "$file. It is deleted at the next backup"
  must merinde backup
  same "  then it goes" "$(newest aside)" ""
  all_right "  and nothing is reported any more" "A day later"

  title "Trying a newer version instead"
  next
  at 'cmd_update:close_change' "$cut" update
  call_home "Yet another day"
  on one sh -c 'docker stop merinde-merinde-1 && image=$(docker inspect --format "{{.Config.Image}}" merinde-merinde-1) &&
    printf "FROM %s\nENTRYPOINT [\"/nothing\"]\n" "$image" | docker build --quiet --tag "$image" -' >/dev/null
  next
  must merinde update
  all_right "it goes on with everything" "Yet another day"
  same "in the newest version" "$(version_of)" "Good $count"
  same "and saves what was there before" "$(opens "$backup_key" "$(newest aside)" "A day later")" yes

  title "Restoring a backup instead"
  next
  at 'cmd_update:close_change' "$cut" update
  file=$(newest merinde)
  call_home "A broken day"
  # The program refuses this data from now on.
  in_database "update migrations.applied set sha256 = '\\x00' where name = (select min(name) from migrations.applied)" >/dev/null
  on one docker stop merinde-merinde-1 >/dev/null
  must lab exec -T one merinde restore "$file" <<< "$backup_key"$'\n'
  has "it works the first time" "$work/out" "Restored ${file##*/}"
  all_right "restored" "Yet another day"
  same "what was here is saved" "$(opens "$backup_key" "$(newest aside)" "A broken day")" yes

  title "A Postgres that hangs"
  on one sh -c 'kill -STOP "$(docker inspect --format "{{.State.Pid}}" merinde-postgres-1)"'
  must on one timeout 100 merinde status
  has "holds nothing up" "$work/out" "the database doesn't answer"
  on one sh -c 'kill -CONT "$(docker inspect --format "{{.State.Pid}}" merinde-postgres-1)"'
}

part_disk() {
  install confirm
  people

  title "A checkout that is cut off"
  local before
  next
  before=$(version_of)
  # As a kill leaves it: git's lock, files half written (this script too), and one that git doesn't know yet. Another
  # git is still at it for a while.
  at 'checkout:git -C "$SOURCE" checkout*' 'cd /opt/merinde
    touch .git/index.lock .git/HEAD.lock
    mkdir /var/lib/merinde/checkout.new
    for file in server/deploy/merinde server/cmd/merinde/main.go; do git show "origin/HEAD:$file" | head -c 5000 > "$file"; done
    echo "delete from public.household;" > server/migrations/29991231000000_new.sql
    cp /bin/sleep /tmp/git-slow
    systemd-run --quiet --working-directory=/opt/merinde /tmp/git-slow 45
    kill -KILL $$' update
  must on one systemctl start merinde-backup.service
  all_right "the nightly backup puts it right" "Acasă"
  same "in the old version" "$(version_of)" "$before"
  same "with exactly its files" "$(on one git -C /opt/merinde status --porcelain)" ""
  same "after the other git was done" "$(on one pgrep git-slow || true)" ""

  # The second update first goes back, and is then cut off in the middle of its own checkout.
  at 'checkout:git -C "$SOURCE" checkout*' "$cut" update
  at 'cmd_update:checkout "$new"' 'git() {
    [[ "$*" != *checkout* ]] || { rm /opt/merinde/server/deploy/merinde; kill -KILL $$; exit; }
    command git "$@"
  }' update
  same "cut off twice: the script is gone" "$(on one ls /opt/merinde/server/deploy/merinde 2>/dev/null || true)" ""
  must merinde repair
  all_right "repair still works" "Acasă"
  same "with exactly the old files" "$(version_of)$(on one git -C /opt/merinde status --porcelain)" "$before"
  must merinde update
  all_right "the next update works" "Acasă"

  title "Files changed by hand"
  on one sh -c 'echo "# mine" >> /opt/merinde/server/README.md'
  same "an update stops" "$(fails merinde update)" yes
  has "and names them" "$work/out" "server/README.md"
  same "they are still there" "$(on one tail -n 1 /opt/merinde/server/README.md)" "# mine"
  on one git -C /opt/merinde checkout --quiet -- .

  title "A full disk"
  next
  before=$(version_of)
  on one sh -c 'fallocate --length $(($(df --output=avail --block-size=1 /small | tail -n 1) - 150000000)) /small/fill'
  same "too little room: an update doesn't begin" "$(fails merinde update)" yes
  has "and says so" "$work/out" "free some space"
  all_right "nothing changed" "Acasă"
  same "the version neither" "$(version_of)" "$before"
  on one rm /small/fill
  must merinde update

  before=$(version_of)
  publish "Spoils the database" "$spoils"
  local step
  for step in 'cmd_update:start' 'go_back:checkout "$old"'; do
    at "$step" 'dd if=/dev/zero of=/small/fill bs=1M status=none || dd if=/dev/zero of=/small/fill2 bs=1k status=none || true' update
    has "full while changing over: it stops" "$work/out" "Nothing was deleted"
    has "and says why" "$work/out" "The disk is full: free some space"
    same "repair stops too" "$(fails merinde repair)" yes
    on one rm -f /small/fill /small/fill2
    must merinde repair
    all_right "with some space it goes back" "Acasă"
    same "to the old version" "$(version_of)" "$before"
    same "with exactly its files" "$(on one git -C /opt/merinde status --porcelain)" ""
  done
}

# --- Restoring it ---

part_restore() {
  install confirm
  people
  local file now=0 step
  same "a second photo" "$(send_photo 2)" 200
  must merinde backup
  file=$(newest merinde)
  on one cp "$file" /origin/backup.tar.age

  title "A power cut at every step"
  on one sh -c "printf '%s\n\n' '$backup_key' > /root/keys"
  for step in 'put_in_place:check_master_key' 'place_photos:mv *' 'put_in_place:open_change restore' 'put_in_place:step "Changing over"' 'put_in_place:swap_in' \
    'put_in_place:start' 'put_in_place:close_change' 'tidy:sql postgres "alter database merinde_before*' 'tidy:save *' 'tidy:drop "$one"'; do
    now=$((now + 1))
    call_home "Home $now"
    # As after a night: the picture is gone too, and only the copy next to the backups is left.
    delete_photo 1
    on one sh -c "rm -f /var/lib/merinde/photos/*/$(photo_id 1).*"
    on one rm -f /tmp/did
    on one env BASH_ENV=/origin/hook.sh "AT=$step" "DO=$cut" sh -c 'merinde restore /origin/backup.tar.age < /root/keys' > "$work/out" 2>&1 || true
    same "  it got to $step" "$(on one sh -c '[ -e /tmp/did ] && echo yes')" yes
    must merinde repair
    case $step in
      *check_master_key | place_photos* | *open_change* | *"Changing over"* | *swap_in)
        photos=2
        all_right "  what was here stays" "Home $now"
        same "  without the deleted photo" "$(opens_photo 1)" "404 404" ;;
      *)
        photos="1 2"
        all_right "  the backup is here" "Acasă"
        same "  what was here before is saved" "$(opens "$backup_key" "$(newest aside)" "Home $now")" yes ;;
    esac
  done

  title "Backups that don't work"
  call_home "Now"
  same "a damaged file is refused" "$(fails lab exec -T one sh -c 'head -c 150000 /origin/backup.tar.age > /tmp/half; merinde restore /tmp/half < /root/keys')" yes
  local first="where name = (select min(name) from migrations.applied)" sum
  sum=$(in_database "select encode(sha256, 'hex') from migrations.applied $first")
  in_database "update migrations.applied set sha256 = '\\x00' $first" >/dev/null
  must merinde backup
  on one cp "$(newest merinde)" /root/odd.tar.age
  in_database "update migrations.applied set sha256 = decode('$sum', 'hex') $first" >/dev/null
  same "one the program can't start with is refused" "$(fails lab exec -T one sh -c 'merinde restore /root/odd.tar.age < /root/keys')" yes
  has "and says so" "$work/out" "Everything is as it was before"
  all_right "nothing changed" "Now"

  title "Photos that can't be found"
  # shellcheck disable=SC2329 # must calls it
  again() { on one sh -c 'merinde restore /origin/backup.tar.age < /root/keys'; }
  local copy
  copy=$(on one sh -c "ls /var/backups/merinde/photos/*$(photo_id 1).*.age")
  on one sh -c "rm /var/lib/merinde/photos/*/$(photo_id 1).* && cp $copy /root/whole.age && head -c 600 /root/whole.age > $copy"
  same "somebody doesn't want to go on without them" \
    "$(fails on one env GO_ON=no expect /origin/restore.exp "" "$backup_key" "" merinde restore /origin/backup.tar.age)" yes
  has "  it had asked" "$work/out" "1 of the 2 photos in this backup can't be found"
  has "  and stops" "$work/out" "nothing was changed"
  same "  that is so" "$(home), $(all_databases)" "Now, merinde "
  must again
  has "a damaged copy is named" "$work/out" "This copy of a photo is damaged: $copy"
  has "it says how many are missing" "$work/out" "1 photos are missing"
  same "the photo is gone, the others are there" "$(opens_photo 1), $(opens_photo 2)" "404 404, 200 200"
  merinde status > "$work/status"
  has "status counts it" "$work/status" "PROBLEM: the files of 1 photos are missing or damaged"
  on one rm "$copy"
  must merinde backup
  has "a backup is made all the same, and says so" "$work/out" "The files of 1 photos are missing"
  same "  its list has what there is" "$(listed "$(newest merinde)")" 2
  on one sh -c "mkdir -p /origin/photos && cp /root/whole.age /origin/photos/${copy##*/}"
  must again
  hasnt "with the folder next to the backup nothing is missing" "$work/out" "missing"
  photos="1 2"
  all_right "restored again" "Acasă"
  same "only the program can read them" "$(on one sh -c 'stat --format "%a %u" /var/lib/merinde/photos/*/* | sort -u')" "600 65532"

  title "Damaged pictures, and too little room"
  # Here the backup has a good copy of 1, and none of 3.
  call_home "Now"
  same "a third photo" "$(send_photo 3)" 200
  on one sh -c "for f in /var/lib/merinde/photos/*/$(photo_id 1).jpg /var/lib/merinde/photos/*/$(photo_id 3).jpg; do truncate --size 600 \$f; done"
  merinde status > "$work/status"
  has "status finds them" "$work/status" "PROBLEM: the files of 2 photos are missing or damaged"
  must merinde backup
  has "the backup says so" "$work/out" "The files of 1 photos are missing or damaged"
  same "  a damaged one isn't in it, a good copy from before is" "$(listed "$(newest merinde)")" "1 2"
  must again
  has "a restore takes the good copy" "$work/out" "This picture is damaged, and comes from the backup"
  all_right "  and all is well" "Acasă"

  same "another photo, which no backup has" "$(send_photo 4)" 200
  on one env BASH_ENV=/origin/hook.sh 'AT=open_photos:photos_in*' 'DO=stat() { echo 99999999999999; }' \
    sh -c 'rm -f /tmp/did; merinde restore /origin/backup.tar.age < /root/keys' > "$work/out" 2>&1 || true
  has "no room for the photos of a backup" "$work/out" "The disk is too full"
  has "  nothing was changed" "$work/out" "nothing was changed"
  on one env BASH_ENV=/origin/hook.sh 'AT=save:copy_photos' 'DO=free_mb() { echo 1023; }' \
    sh -c 'rm -f /tmp/did; merinde restore /origin/backup.tar.age < /root/keys' > "$work/out" 2>&1 || true
  has "no room for those of the data from before" "$work/out" "is kept in Postgres"
  same "  so it stays there" "$(all_databases | grep -c merinde_aside_)" 1
  must merinde backup
  same "  until all of it is saved" "$(listed "$(newest aside)"), $(all_databases)" "1 2 4, merinde "
  all_right "  and nothing is left" "Acasă"
  # Its pictures are older than what is here, and must not go because of that.
  pictures_are_old
  must merinde backup
  all_right "a night later" "Acasă"
}

part_moving() {
  install confirm
  people
  local old_backup_key=$backup_key old_master_key=$master_key file wrong
  # shellcheck disable=SC2329 # fails and must call it
  restore() { printf '%s\n%s\n' "$1" "$2" | lab exec -T "$server" merinde restore /origin/backup.tar.age > "$work/out" 2>&1; }
  must merinde backup
  on one sh -c "cp $(newest merinde) /origin/backup.tar.age && cp -r /var/backups/merinde/photos /origin/photos"

  title "A new server for an old one"
  lab stop one
  begin two
  # shellcheck disable=SC2086
  must on two expect /origin/restore.exp /origin/backup.tar.age "$old_backup_key" "$old_master_key" $command install $names
  has "installing asks for the backup" "$work/out" "Restored backup.tar.age, with 2 accounts"
  hasnt "and makes no new keys" "$work/out" "Make a NEW entry"
  same "its first backup has the photo, with this server's own key" "$(listed "$(newest merinde)") $(on two sh -c 'ls /origin/photos /var/backups/merinde/photos | grep age | sort | uniq --repeated')" "1 "
  all_right "a new server" "Acasă"
  same "signing in works" "$(code_of sign_in ana bogdan "$password")" 200
  same "the AI works with the saved key" "$(code_of shopping)" 200
  app_code "$secret"
  same "the admin's authenticator works" \
    "$(site sign-in "{\"email\":\"ana@example.test\",\"password\":\"$password\",\"code\":\"$shown\"}")" '{"setup":null}'
  same "its backups open with the old key" "$(opens "$old_backup_key" "$(newest merinde)" ana@example.test)" yes

  title "A server that was used with keys of its own"
  lab rm --stop --force --volumes two >/dev/null 2>&1
  begin two
  install confirm
  lab exec -T two merinde user add cora@example.test <<< "$password" >/dev/null
  wrong=$(openssl rand -base64 32)
  same "another backup key is refused" "$(fails restore "$backup_key" "")" yes
  same "a wrong master key is refused" "$(fails restore "$old_backup_key" "$wrong")" yes
  has "and says so" "$work/out" "This master key is the wrong one"
  same "the server's own is still there" "$(on two sed -n 's/^MERINDE_MASTER_KEY=//p' /etc/merinde/settings)" "$master_key"
  must on two expect /origin/restore.exp "" "$old_backup_key" "$wrong,$old_master_key" merinde restore /origin/backup.tar.age
  has "typed wrong, it asks again" "$work/out" "The master key is the right one"
  has "it says to keep both entries" "$work/out" "keep both entries"
  has "and how long the file with what was here stays" "$work/out" "which is deleted after $(on two date --date '14 days' +%F)"
  all_right "restored" "Acasă"
  same "the AI works with the saved key" "$(code_of shopping)" 200
  file=$(newest aside)
  same "what was here opens with the server's own key" "$(opens "$backup_key" "$file" cora@example.test)" yes
  same "and with the one just typed" "$(opens "$old_backup_key" "$file" cora@example.test)" yes
  same "the master key from before is kept" "$(on two sh -c 'grep -hc -F -- "$1" /etc/merinde/settings.2*' - "$master_key")" 1

  title "Without the old master key"
  lab rm --stop --force --volumes two >/dev/null 2>&1
  begin two
  on two rm -r /origin/photos
  # shellcheck disable=SC2086
  on two expect /origin/restore.exp /origin/backup.tar.age "$old_backup_key" "" $command install $names > "$work/out" 2>&1 || true
  has "without the photos it asks" "$work/out" "1 of the 1 photos in this backup can't be found"
  photos=
  has "it says what to do" "$work/out" "sudo merinde admin reset-code EMAIL"
  has "and shows the new master key" "$work/out" "$(on two sed -n 's/^MERINDE_MASTER_KEY=//p' /etc/merinde/settings)"
  merinde status > "$work/status" 2>&1 || true
  has "nobody confirmed it: status says so" "$work/status" "PROBLEM: nobody has saved the master key yet"
  install confirm
  same "installing again shows it again" "$master_key" "$(on two sed -n 's/^MERINDE_MASTER_KEY=//p' /etc/merinde/settings)"
  same "and only that one" "$backup_key" ""
  has "for a new entry with a date" "$work/out" "\"Merinde server, $(on two date +%F)\""
  merinde status > "$work/status" 2>&1 || true
  has "status names the missing photo" "$work/status" "PROBLEM: the files of 1 photos are missing or damaged"
  delete_photo 1
  all_right "restored" "Acasă"
  # shellcheck disable=SC2119
  same "the AI is off" "$(shopping | json error.code)" ai_unavailable
  merinde admin reset-code ana@example.test >/dev/null
  set_up_admin
  same "until the key is saved again" "$(code_of shopping)" 200
}

"part_$part"
echo
echo "deploy, $part: all $passed checks passed"
