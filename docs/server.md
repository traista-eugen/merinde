# Your own server

From renting a server to both phones signed in. You need no experience with servers: copy each line, one at a time. Set aside an hour; most of it is waiting.

## 1. Rent a server

Any provider will do. What matters:

| | Choose |
|-|--------|
| System | **Ubuntu 24.04 LTS** or newer, with nothing else on it |
| Memory | **2 GB**. 1 GB works too: updates then take longer |
| Disk | **20 GB** or more |
| Address | Its own public **IPv4** address; IPv6 as well if it's included |
| Place | In the EU |
| Sign-in | With an **SSH key**, not a password. If the provider asks for your key, this shows it: |

```bash
cat ~/.ssh/id_ed25519.pub || (ssh-keygen -t ed25519 && cat ~/.ssh/id_ed25519.pub)
```

If the provider has a firewall of its own, open ports 22, 80 and 443 in it.

## 2. Point two names at it

You need a domain, such as `example.org`. Where you manage it, add for the server's address:

| Type | Name | Value |
|------|------|-------|
| A | `api` | The server's IPv4 address |
| A | `admin` | The same |
| AAAA | `api` and `admin` | The server's IPv6 address. Only if it has one; a wrong one is worse than none |

If you use Cloudflare, set both to "DNS only" (grey cloud).

## 3. Install

Sign in to the server. Some providers use `ubuntu@` instead of `root@`:

```bash
ssh root@api.example.org
```

Then, on the server, with your two names:

```bash
sudo apt-get update && sudo apt-get install -y git && sudo git clone https://github.com/traista-eugen/merinde.git /opt/merinde
```

```bash
sudo /opt/merinde/server/deploy/merinde install api.example.org admin.example.org
```

It takes 5 to 15 minutes. At the end it shows **two keys, the backup key only this once**. Save both in your password manager, as "Merinde server":

| Key | Without it |
|-----|-----------|
| Backup key | No backup can be opened, by anyone |
| Master key | After a restore, the AI keys and the admin's authenticator have to be set up again |

The certificates for HTTPS come from Let's Encrypt; installing accepts [its terms](https://letsencrypt.org/repository/).

If it stops, it says why. Put that right and run the same line again.

## 4. Make the accounts

One for each person, on the server. It asks for a password (at least 8 characters):

```bash
sudo merinde user add ana@example.org
```

Then let yourself into the admin website, and **do step 5 at once**: it only works for an hour.

```bash
sudo merinde admin add ana@example.org
```

## 5. Turn on the AI

1. Open `https://admin.example.org`. Sign in, and leave the code empty.
2. Scan the picture with an authenticator app, such as the one in your password manager, and type its six digits.
3. Save the key of an AI provider ([which ones](ai-models.md)).

## 6. The phones

1. In `ios/Config/Local.xcconfig` on the Mac: `MERINDE_SERVER = https:/$()/api.example.org`. Keep the `$()`.
2. Install the app on both phones from Xcode ([ios/README.md](../ios/README.md)).
3. On the first phone: sign in, make the household, and share its invite code. On the second: sign in and enter the code.

## 7. Copies of the backups

The server makes one every night at 03:15 and keeps 14 days. They are lost together with the server, so **fetch them to your Mac, for example once a week**, from the folder with this project:

```bash
server/deploy/fetch-backup.sh root@api.example.org
```

They land in `Merinde backups` in your home folder, for 90 days. They are encrypted, so another copy in iCloud or on a USB stick is fine. The keys don't belong next to them.

## Every day

On the server:

| To | Run |
|----|-----|
| See whether everything is all right | `sudo merinde status` |
| Get the newest version | `sudo merinde update` |
| Add someone, or change a password | `sudo merinde user add EMAIL`, `sudo merinde user password EMAIL` |
| Remove an account; the household's data stays | `sudo merinde user remove EMAIL` |
| Make a backup now | `sudo merinde backup` |
| Read the last messages | `sudo merinde logs` |

- **An update** makes a backup first. The app doesn't answer for up to a minute. If the new version doesn't work, the old one comes back by itself, with all data.
- **Update once a month**, also when nothing new is in the app: it brings the security fixes of Postgres and Go. Ubuntu's own come by themselves, and may restart the server at 04:30 (server time).
- The admin website warns when the last backup is too old or a certificate has a problem.

## When something breaks

Start with `sudo merinde status` on the server. It names each problem.

| What you see | What to do |
|--------------|------------|
| A name "leads nowhere yet" or to "another server" | Check step 2: both names, both kinds of address. A change can take an hour. The server looks again by itself |
| "port 80 doesn't answer" | The provider's own firewall: open ports 80 and 443. If the address isn't this server's: step 2 |
| The app says there is no connection | Open `https://api.example.org/v1/health` on the phone. If it answers, the app has another address: step 6. If not: `sudo merinde status` |
| The program doesn't run | `sudo merinde logs` says why. Then `sudo merinde install` starts everything again and keeps all data |
| "Too many attempts" | Wait 10 minutes |
| A forgotten password | `sudo merinde user password EMAIL` |
| The phone with the authenticator is lost | `sudo merinde admin reset-code EMAIL`, then step 5 within an hour |
| The AI doesn't answer | The admin website shows which key fails |
| The disk is nearly full | `sudo docker system prune --all` deletes what old versions left behind; never add `--volumes` |
| Data was deleted by mistake | Restore a backup from before it (below). What was added since is gone too |
| The server is gone or was broken into | Rent a new one, do steps 1 to 3 with the same names, then restore. After a break-in also make new AI keys at the provider and new passwords |

### Restore a backup

On a new server, first copy the newest file to it, from your Mac:

```bash
scp ~/"Merinde backups"/merinde-20261228T031500Z.tar.age root@api.example.org:/root/
```

Then on the server:

```bash
sudo merinde restore /root/merinde-20261228T031500Z.tar.age
```

- It asks for the backup key and the master key from your password manager, as they were for that backup. Phones stay signed in and the AI keys work.
- **Without the old master key** press Enter there. Accounts and data come back. Then run `sudo merinde admin reset-code EMAIL` and do step 5 again.
- The two old keys then belong to the new server too. Delete the ones its installation showed.
- What is on the server is saved first, and put back if the restore fails.

## What is where

| | |
|-|-|
| The program's source and this command | `/opt/merinde` |
| Settings, with the master key and the database's password. Only root can read it | `/etc/merinde/settings` |
| The database and the certificates | `/var/lib/merinde` |
| Backups | `/var/backups/merinde` |
