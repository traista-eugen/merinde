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

**A new server for one you had before?** Do [this](#a-new-server-for-an-old-one) first.

Sign in to the server. If your provider uses `ubuntu@` instead of `root@`, do the same in every line below:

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

If the first line says "Could not get lock", the server is installing its own updates: wait five minutes and repeat it.

It takes 5 to 15 minutes. At the end it shows **two keys, the backup key only this once**. Save both in your password manager, in a **new entry with the date**, such as "Merinde server, 2026-12-28". Never change an older entry: only its keys open the backups of its time. Then paste the backup key back, so it's certain that you have it.

| Key | Without it |
|-----|-----------|
| Backup key | No backup can be opened, by anyone |
| Master key | After a restore, the AI keys and the admin's authenticator have to be set up again |

The certificates for HTTPS come from Let's Encrypt; installing accepts [its terms](https://letsencrypt.org/repository/).

If it stops, or the window closes, run the same line again. If it says why it stopped, put that right first.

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
2. Put the app on both phones with [TestFlight](testflight.md).
3. On the first phone: sign in, make the household, and share its invite code. On the second: sign in and enter the code.

## 7. Copies of the backups

The server makes one every night at 03:15 and keeps 14 days. They are lost together with the server, so **fetch them to your Mac, for example once a week**, from the folder with this project:

```bash
server/deploy/fetch-backup.sh root@api.example.org
```

They land in `Merinde backups` in your home folder, with the `aside-…` files that a restore or a failed update leaves. The photos are in its folder `photos`, each only once, and `….photos` lists which ones a backup needs: keep them all together. Each time, copies older than 90 days are deleted there, but never the two newest. They are encrypted, so another copy in iCloud or on a USB stick is fine; **those you have to delete yourself**, too. The keys don't belong next to them.

**The first time, look into the folder:** there should be at least one `merinde-….tar.age` with its `….photos`, and in `photos` as many files as the last line says. The Mac's own copying program was tried with a folder in place of the server, but never yet over the internet.

- **"there is no list of the photos of …"** is right for backups from before the app had photos. Nothing is wrong; until they are gone from the Mac, no photo is deleted there.
- **When the server is gone,** the photos on the Mac all stay, also those of backups older than 90 days. Delete the folder yourself when you no longer need it.

## Every day

On the server:

| To | Run |
|----|-----|
| See whether everything is all right | `sudo merinde status` |
| Get the newest version | `sudo merinde update` |
| Add someone, or change a password | `sudo merinde user add EMAIL`, `sudo merinde user password EMAIL` |
| Remove an account; the household's data stays | `sudo merinde user remove EMAIL` |
| Make a backup now | `sudo merinde backup` |
| Make a new backup key, when you lost it. Older backups still need the old one | `sudo merinde new-key` |
| Read the last messages | `sudo merinde logs` |

- **An update** makes a backup first. The app doesn't answer for up to a minute. If the new version doesn't work, the old one comes back by itself, with all data.
- **Update the project on your Mac too:** `git pull` in its folder. An old `fetch-backup.sh` says "All right" but copies no photos.
- **Don't edit files in `/opt/merinde`.** An update stops when it finds such edits; going back after an interrupted one throws them away.
- **Update once a month**, also when nothing new is in the app: it brings the security fixes of Postgres and Go. Ubuntu's own come by themselves, and may restart the server at 04:30 (server time).
- **An update runs what is on `main` on GitHub, with all rights on the server.** So whoever gets into the GitHub account gets into the server: turn on two-step sign-in there.
- The admin website warns when the last backup is too old or a certificate has a problem.

## When something breaks

Start with `sudo merinde status` on the server. It names each problem.

| What you see | What to do |
|--------------|------------|
| A name "leads nowhere yet" or to "another server" | Check step 2: both names, both kinds of address. A change can take an hour. The server looks again by itself |
| "port 80 doesn't answer" | The provider's own firewall: open ports 80 and 443. If the address isn't this server's: step 2 |
| The app says there is no connection | Open `https://api.example.org/v1/health` on the phone. If it answers, the app has another address: step 6. If not: `sudo merinde status` |
| The program doesn't run, or an update or restore was interrupted | `sudo merinde repair` finishes it or goes back, and starts everything. If people may have used the new version already, it first says what would be missing and asks. If that doesn't help, `sudo merinde logs` says why |
| "what people entered … isn't in the app" | An update went back after people had used the new version. The data from that time is in the file it names. If you don't need it, or have copied it: `sudo merinde confirm`. Until then it is kept |
| "the app takes no new photos" | Less than 3 GB of the disk is free. New photos wait on the phones; everything else works. Make room as in the row about a full disk, or rent a bigger one |
| "new backups may be without the newest photos", or "not all photos" | Less than 1 GB is free. The backup has all the data, but not the photos sent last. Make room as in the row about a full disk, then `sudo merinde backup`. An update doesn't begin before that |
| "the files of … photos are missing or damaged" | `sudo merinde backup`, and then `sudo merinde restore` with the file it names: that takes the good copies the server has. If some are still missing, copy the folder `photos` from your Mac to the server (below), that same file next to it, and restore it from there |
| "Too many attempts" | Wait 10 minutes |
| A forgotten password | `sudo merinde user password EMAIL` |
| The phone with the authenticator is lost | `sudo merinde admin reset-code EMAIL`, then step 5 within an hour |
| The AI doesn't answer | The admin website shows which key fails |
| The disk is full, or nearly | `sudo docker builder prune --all --force` makes some room. Then `sudo merinde status`; if it finds a problem, `sudo merinde repair`. After that `sudo docker system prune --all` deletes what old versions left behind |
| Data was deleted by mistake | Restore a backup from before it (below). What was added since is gone too |
| The server is gone or was broken into | [A new server for an old one](#a-new-server-for-an-old-one). After a break-in also make new AI keys at the provider and new passwords |
| "REMOTE HOST IDENTIFICATION HAS CHANGED" | Expected only right after you rented a new server: step 2 [there](#a-new-server-for-an-old-one). At any other time someone may be in between: don't sign in, and ask the provider |

### Restore a backup

Copy the newest file from your Mac to the server, and the photos:

```bash
scp "$(ls ~/"Merinde backups"/merinde-*.tar.age | tail -n 1)" root@api.example.org:
```

```bash
scp -r ~/"Merinde backups"/photos root@api.example.org:
```

Then on the server, with the name of that file:

```bash
sudo merinde restore ~/merinde-20261228T031500Z.tar.age
```

- **The photos** must be in a folder `photos` next to the file. It says how many it can't find, and asks before it goes on without them. **To bring them the first time is best:** later you have to restore this same backup again, and what people entered since goes aside. A newer backup of a new server doesn't help, as it has another key for the photos. On the same server you can leave out the second line: it looks at its own copies too, which it keeps for 14 days.
- It asks for the backup key and the master key: from the entry in your password manager **from the time of that backup**. Phones stay signed in and the AI keys work.
- **Without the old master key** only press Enter there. Accounts and data come back. Then run `sudo merinde admin reset-code EMAIL` and do step 5 again. A new server shows its own new master key and asks for it back, like the backup key: save it in a new entry with the date.
- **Once everything is there,** delete what you copied, on the server: `rm -r ~/photos ~/merinde-*.tar.age`. Nothing else ever deletes it, and it has photos people may have deleted since.
- What is on the server now is saved as `aside-….tar.age` in `/var/backups/merinde`, and deleted after 14 days. The server's own backup key opens it, and so does the one you just typed. If the restore fails, everything stays as it was.
- From then on the server uses the backup key you typed. Keep its former entry too, for as long as you keep backups from its time.

### A new server for an old one

**Keep the "Merinde server" entry in your password manager as it is.** Without its backup key all data is lost.

1. Rent a server (step 1). Change the addresses of both names to the new one (step 2), and wait until they lead there: `ping -c 1 api.example.org` shows the address.
2. The new server has the same name but isn't the same computer, so your Mac refuses it. Make the Mac forget the old one. Repeat it with `admin.example.org` or the IP address if you ever signed in with those:

```bash
ssh-keygen -R api.example.org
```

3. Copy the newest backup and the photos to it, with both `scp` lines above. Delete them there when all is done, as it says above.
4. Do step 3. When it asks whether you have a backup of an earlier server, type `yes`. It finds the file, and asks for the old keys. With both of them there are no new ones to save. Without the old master key it shows a new one: save it as it says.

## What is where

| | |
|-|-|
| The program's source and this command | `/opt/merinde` |
| Settings, with the master key, the photos' key and the database's password. Only root can read it | `/etc/merinde/settings` |
| The database, the certificates and the photos | `/var/lib/merinde` |
| Settings from before a restore, if the keys changed | `/etc/merinde/settings.` and the time |
| Backups, with the photos in the folder `photos` | `/var/backups/merinde` |
