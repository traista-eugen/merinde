# 0012: One server, installed and updated by our own script

- **Status:** accepted
- **Date:** 2026-12-28

## Context

The backend ([0010](0010-own-go-backend.md)) has to run on a small rented Linux server, kept by someone who isn't a server administrator. The limits on signing in need every visitor's real address, and Docker's own port forwarding can hide it.

## Options considered

1. **The visitor's address:** both containers on the server's own network; Docker's forwarding with its settings changed; a proxy in front that passes the address on.
2. **HTTPS:** in the program (`autocert`); a proxy such as Caddy.
3. **Install:** one bash script and Docker Compose, built from the public repository; an image from a registry; a tool such as Ansible.
4. **Backups:** `age` with a key only the person has; one password for both ways; a paid storage service.

## Decision

- **The server's own network** for both containers. There is no forwarding, so the question doesn't come up for IPv4 or IPv6, and the firewall (`ufw`) counts, which Docker's published ports go around. Postgres listens on 127.0.0.1 only, with a password.
- **HTTPS in the program.** It asks for a certificate only after checking that the name leads to it, so a wrong DNS entry doesn't use up Let's Encrypt's few tries.
- **One script, `merinde`,** for Ubuntu 24.04 or newer. It builds the image on the server: no registry or account is needed.
- **`age` backups.** The server keeps only the half that locks, so someone who copies its backups can't open them. A command on the Mac fetches them.
- **Photos have a key of their own** (2026-12-30, [#116](https://github.com/traista-eugen/merinde/issues/116)), which stays on the server and is inside every backup. Each photo is encrypted once and stays valid with every backup key. The other way, encrypting all of them again for a new backup key, needs as much free disk as there are photos. The price: whoever gets into the server as root can also open the copies of photos deleted in the last 14 days. Someone who only has the backups still can't open anything.
- **A failed or interrupted update or restore goes back,** database included. A question that isn't answered is never "no", and nothing that could be the only copy is deleted before what replaces it is proven: the database from before stays until the new one runs, and the newer one is saved before it goes.
- **Once people could use the new version, nothing goes back unattended.** Only the update or restore someone has just started still does, within its 3 minutes. The program itself removes the mark "never used" before its first answer. After that a night in which something doesn't start changes nothing; `merinde repair` says what would be missing and asks.
- **A backup key counts only after someone pasted it back,** and a master key only if it opens what is stored.

## Consequences

- The server is for Merinde alone: ports 80, 443 and 5432 have to be free.
- Anyone on the server may open ports from 80 up, not only root. Nobody else has an account there.
- **`merinde update` runs what is on `main` as root.** Whoever controls the GitHub account controls the server, so the account needs two-step sign-in.
- Building needs about 1 GB of memory for a few minutes, so small servers get swap.
- An update stops the app for up to a minute and needs free disk for a second copy of the database, and a third when it goes back. It doesn't begin without that room.
- A lost backup key makes every backup useless. It is shown once and must be saved. A new one helps only for the backups after it.
- Fetching the copies is up to the person; nothing does it for them.
