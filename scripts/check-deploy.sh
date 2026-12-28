#!/usr/bin/env bash
# Tries server/deploy for real: installs it on a made-up Ubuntu server in Docker, with names and a certificate
# authority of its own, then updates it, breaks it, and restores it on a second, empty server. Needs Docker, Go and
# Node, the internet, and about 6 minutes. Run it after changing server/deploy, server/Dockerfile or internal/https.
# Usage: scripts/check-deploy.sh [--keep]
#   --keep  leave the made-up servers running afterwards, to look around
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

keep=false
[ "${1:-}" != --keep ] || keep=true
work=$(mktemp -d)
export ORIGIN=$work/origin
mkdir "$ORIGIN"
lab() { docker compose --progress quiet --project-name merinde-check-deploy --file server/deploy/tests/compose.yaml --profile later "$@"; }
# shellcheck disable=SC2329 # the trap calls it
cleanup() {
  if $keep; then
    echo "still running: docker compose -p merinde-check-deploy ps    (source: $work)"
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
  # As on a real one. Docker lowers it for its containers.
  on "$server" sysctl --quiet --write net.ipv4.ip_unprivileged_port_start=1024
  on "$server" sh -c '
    mkdir -p /etc/merinde && echo MERINDE_ACME_URL=https://pebble:14000/dir > /etc/merinde/settings
    git config --system safe.directory "*"
    git clone --quiet file:///origin/merinde.git /opt/merinde
    systemd-run --quiet --unit fakeai /origin/fakeai -listen 127.0.0.1:8099 -wait 0s'
}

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

# --- Here it begins ---

title "Preparing"
git init --quiet --bare --initial-branch main "$ORIGIN/merinde.git"
arch=$(docker version --format '{{.Server.Arch}}')
(cd server && CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build -o "$ORIGIN/fakeai" ./cmd/fakeai)
lab build one
lab up --detach authority
lab cp authority:/test/certs/pebble.minica.pem "$work/authority.pem"
publish "The first version"

title "Install"
begin one
lab up --detach ana bogdan
trust ana
trust bogdan
install=/opt/merinde/server/deploy/merinde
same "a name with https:// is refused" "$(fails on one $install install https://api.merinde.test admin.merinde.test)" yes
started=$(date +%s)
on one $install install api.merinde.test admin.merinde.test > "$work/install" 2>&1 || { tail -n 40 "$work/install"; exit 1; }
echo "installed in $(($(date +%s) - started)) s"
has "it says that it runs" "$work/install" "Merinde runs."
backup_key=$(sed -n 's/^Backup key: *//p' "$work/install")
master_key=$(sed -n 's/^Master key: *//p' "$work/install")
on one $install install > "$work/again" 2>&1 || { tail -n 40 "$work/again"; exit 1; }
hasnt "a second install changes nothing and shows no key" "$work/again" "$master_key"
merinde status > "$work/status"
hasnt "status finds no problem" "$work/status" PROBLEM
same "only root reads the settings" "$(on one stat --format '%a %U' /etc/merinde/settings)" "600 root"
same "the server doesn't keep the backup key" "$(on one grep -rlF -- "$backup_key" /etc /opt /var/lib/merinde /var/log /root || true)" ""

title "Accounts"
for name in ana bogdan; do
  lab exec -T one merinde user add "$name@example.test" <<< "$password" >/dev/null
done
merinde admin add ana@example.test >/dev/null
token=$(sign_in ana ana "$password" | json token)
api "$token" /v1/household --data '{"name":"Acasă"}' >/dev/null
same "a signed-in phone reads its household" "$(api "$token" /v1/household | json name)" "Acasă"

title "The admin website"
secret=$(site sign-in "{\"email\":\"ana@example.test\",\"password\":\"$password\",\"code\":\"\"}" | json setup.secret)
app_code "$secret"
site code "{\"code\":\"$shown\"}" >/dev/null
site settings '{"action":"save_key","provider":"anthropic","key":"sk-ant-test-0123456789abcdefWXYZ"}' > "$work/state"
has "it saves an AI key" "$work/state" '"last4":"WXYZ"'
same "it shows the last backup" "$(json state.server.backup.at < "$work/state" | cut -c1-2)" 20
same "and both certificates" "$(json state.server.certificates.length < "$work/state")" 2
same "the AI works" "$(code_of shopping)" 200

title "Names, addresses and ports"
same "HTTP leads to HTTPS" "$(code_of ask ana http://api.merinde.test/v1/household)" 301
for version in -4 -6; do
  for _ in $(seq 10); do sign_in ana nobody wrong $version >/dev/null; done
  same "one home's wrong passwords ($version) are counted" "$(code_of sign_in ana nobody wrong $version)" 429
  same "and don't count for another home" "$(code_of sign_in bogdan nobody wrong $version)" 401
done
one4=$(on ana getent ahostsv4 api.merinde.test | awk 'NR == 1 {print $1}')
one6=$(on ana getent ahostsv6 api.merinde.test | awk 'NR == 1 {print $1}')
on one systemd-run --quiet --unit stray python3 -m http.server 8000 2>/dev/null || true
for address in "$one4" "$one6"; do
  open=
  # The rest of the well-known ones, and the databases'.
  for port in 21 22 25 53 80 111 443 2375 2376 5432 8000 8080 9000; do
    ! on ana timeout 1 bash -c "</dev/tcp/$address/$port" 2>/dev/null || open="$open $port"
  done
  same "open on $address" "$open" " 22 80 443"
done
merinde logs > "$work/logs"
on one docker logs merinde-postgres-1 >> "$work/logs" 2>&1
for private in 10.213.0.10 fd00:213 example.test "$password" "$token" sk-ant; do
  hasnt "the logs don't have: ${private:0:20}" "$work/logs" "$private"
done

title "Backup"
on one touch --date '20 days ago' /var/backups/merinde/merinde-20200101T000000Z.tar.age
on one systemctl start merinde-backup.service
same "old ones are deleted" "$(on one ls /var/backups/merinde | grep -c 20200101 || true)" 0
same "the nightly one is planned" "$(on one systemctl is-active merinde-backup.timer)" active
on ana sh -c 'mkdir -p /root/.ssh && ssh-keygen -q -t ed25519 -N "" -f /root/.ssh/id_ed25519 && printf "StrictHostKeyChecking accept-new\n" > /root/.ssh/config'
on ana cat /root/.ssh/id_ed25519.pub > "$work/key.pub"
lab exec -T one sh -c 'mkdir -p -m 700 /root/.ssh && cat > /root/.ssh/authorized_keys' < "$work/key.pub"
lab cp server/deploy/fetch-backup.sh ana:/fetch-backup.sh
on ana /fetch-backup.sh root@api.merinde.test /copies > "$work/fetch"
has "another computer fetches it" "$work/fetch" "All right."
on ana sh -c 'cat "$(ls /copies/*.age | tail -n 1)"' > "$ORIGIN/backup.tar.age"
hasnt "nothing in it can be read" "$ORIGIN/backup.tar.age" "example.test"

title "Updates"
publish "A good one" 'echo "// a comment" >> server/cmd/merinde/main.go'
merinde update > "$work/out" 2>&1 || { tail -n 40 "$work/out"; exit 1; }
has "a good one is taken" "$work/out" "Updated."
good=$(on one git -C /opt/merinde rev-parse HEAD)
same "everything is still there" "$(api "$token" /v1/household | json name)" "Acasă"

goes_back() { # <what>
  same "$1: the update says so" "$(fails merinde update)" yes
  has "$1: and names the way back" "$work/out" "with everything as it was"
  same "$1: the old version is back" "$(on one git -C /opt/merinde rev-parse HEAD)" "$good"
  same "$1: and runs, with everything in it" "$(api "$token" /v1/household | json name)" "Acasă"
  same "$1: nothing is left over" "$(on one docker exec -u postgres merinde-postgres-1 psql -Atc "select count(*) from pg_database where datname like 'merinde%'")" 1
}
publish "Doesn't build" 'echo "not Go" >> server/cmd/merinde/main.go'
goes_back "a version that doesn't build"
publish "Changes the database, then doesn't start" '
  echo "delete from public.households;" > server/migrations/20991231000000_bad.sql
  sed -i.bak "s/^func main() {/func main() { if len(os.Args) == 1 || os.Args[1] == \"serve\" { defer os.Exit(1) }/" server/cmd/merinde/main.go; rm server/cmd/merinde/main.go.bak'
goes_back "a version that spoils the database"
publish "A good one again"

title "An update that is cut off"
# cut <signal>: starts an update and stops it while the app is off
cut() {
  lab exec -T --detach one sh -c 'merinde update > /tmp/cut 2>&1'
  for _ in $(seq 1200); do
    ! on one grep -q 'Changing over' /tmp/cut 2>/dev/null || break
    sleep 0.2
  done
  on one pkill "-$1" -f 'bash /usr/local/bin/merinde update'
}
same "it's an update to something else" "$(on one git -C /opt/merinde rev-parse HEAD)" "$good"
cut HUP # as when the connection to the server breaks
for _ in $(seq 60); do
  on one pgrep -f 'bash /usr/local/bin/merinde update' >/dev/null || break
  sleep 1
done
same "a closed window: the old version is back at once" "$(on one git -C /opt/merinde rev-parse HEAD)" "$good"
same "with everything in it" "$(api "$token" /v1/household | json name)" "Acasă"
on one rm /tmp/cut
cut KILL # as when the power goes
sleep 5 # what it had started
on one docker kill merinde-merinde-1 >/dev/null 2>&1 || true
merinde status > "$work/status" 2>&1 || true
has "a power cut: status says so" "$work/status" "interrupted"
on one systemctl start merinde-backup.service
same "the nightly backup puts it right" "$(api "$token" /v1/household | json name)" "Acasă"
merinde update > "$work/out" 2>&1 || { tail -n 40 "$work/out"; exit 1; }
has "and the next update works" "$work/out" "Updated."
merinde status > "$work/status"
hasnt "and nothing is left over" "$work/status" PROBLEM

title "Restore on an empty server"
lab stop one
begin two
on two $install install api.merinde.test admin.merinde.test > "$work/install2" 2>&1 || { tail -n 40 "$work/install2"; exit 1; }
restore() { printf '%s\n%s\n' "$1" "$2" | lab exec -T two merinde restore /origin/backup.tar.age > "$work/out" 2>&1; }
same "another backup key is refused" "$(fails restore "$(sed -n 's/^Backup key: *//p' "$work/install2")" "")" yes
restore "$backup_key" "$master_key" || { tail -n 40 "$work/out"; exit 1; }
has "it restores" "$work/out" "with 2 accounts"
same "the phone is still signed in" "$(api "$token" /v1/household | json name)" "Acasă"
same "signing in works" "$(code_of sign_in ana bogdan "$password")" 200
same "the AI works with the saved key" "$(code_of shopping)" 200
app_code "$secret"
same "the admin's authenticator works" \
  "$(site sign-in "{\"email\":\"ana@example.test\",\"password\":\"$password\",\"code\":\"$shown\"}")" '{"setup":null}'
same "a restart changes nothing" "$(on two $install install >/dev/null 2>&1; api "$token" /v1/household | json name)" "Acasă"

title "Restore with another master key"
restore "$backup_key" "$(openssl rand -base64 32)" || { tail -n 40 "$work/out"; exit 1; }
same "the phone is still signed in" "$(api "$token" /v1/household | json name)" "Acasă"
# shellcheck disable=SC2119
same "the AI is off" "$(shopping | json error.code)" ai_unavailable
merinde admin reset-code ana@example.test >/dev/null
secret=$(site sign-in "{\"email\":\"ana@example.test\",\"password\":\"$password\",\"code\":\"\"}" | json setup.secret)
last_step=0
app_code "$secret"
site code "{\"code\":\"$shown\"}" >/dev/null
site settings '{"action":"save_key","provider":"anthropic","key":"sk-ant-test-0123456789abcdefWXYZ"}' > "$work/state"
same "until the key is saved again" "$(code_of shopping)" 200

echo
echo "deploy: all $passed checks passed"
