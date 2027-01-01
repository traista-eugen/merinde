# Recipe photos

_2026-12-29. In the MVP ([#116](https://github.com/traista-eugen/merinde/issues/116), [#117](https://github.com/traista-eugen/merinde/issues/117), [#118](https://github.com/traista-eugen/merinde/issues/118)). Built on the server: storage (2026-12-30), and covers and step photos (2026-12-31). In the app: covers and step photos (2026-12-31), and photos in cooking mode (2027-01-01)._

Your own photos: one on the recipe, and as many as you need on its steps, to see next time how it should look at each stage.

| Part | What | Needs |
|------|------|-------|
| 1 ([#117](https://github.com/traista-eugen/merinde/issues/117)) | Your photo on a recipe | Storage ([#116](https://github.com/traista-eugen/merinde/issues/116)) |
| 2 ([#118](https://github.com/traista-eugen/merinde/issues/118)) | Photos on the steps | Storage, cooking mode ([#112](https://github.com/traista-eugen/merinde/issues/112)) |
| 3 ([#116](https://github.com/traista-eugen/merinde/issues/116)) | Storage on our server; built first | Our own server ([#92](https://github.com/traista-eugen/merinde/issues/92)) |

## 1. Your photo on a recipe

- **Where it shows:** the recipe's header, the recipe list, the plan. Without a photo everything stays as today, with the cover colour. A dark gradient keeps the title readable on any photo.
- **Adding:** the button in the header → Take a photo or Choose from library → place it in the 4:3 frame → done. "Cooked it" also offers "Take a photo of the dish". Only the part in the frame is kept.
- **From a step:** any step photo can be made the cover, from the full-screen view.
- **Variants:** a variant shows its own photo, else the recipe's. With more than one variant the app asks where a new photo goes: all variants, or only this one. A variant that has its own changes only that.
- **Replaced or removed:** a photo that nothing else shows is deleted within a day. The sheet says so before.
- **Not touched by the AI:** a change makes a new version, and the photo stays.

## 2. Photos on the steps

- **Adding:** a camera button on each step, on the recipe page and in cooking mode. Up to 5 per step and 60 per variant, each with an optional caption ("this brown, not darker").
- **Looking:** small tiles under the step; a tap opens them full screen, with zoom and swiping.
- **Moving and deleting:** from the full-screen view. Deleting removes the photo from every version and variant, for everyone; the question says so ("Also in Original"). "Only from this variant" takes it off here, also as this variant's own cover, and keeps it there.
- **Needs internet:** moving, making it the cover, and deleting. A photo that still waits can get a caption or be deleted; the rest comes once it is sent.

### When the recipe changes

An AI change can reword, add, remove or reorder steps, so a step's number isn't enough to find it again.

- **Each version has its own list** of which photo is on which step, so the history shows an older version with its own photos, and restoring brings them back.
- **On a new version the server carries them over.** The model says for each new step which old step it was (`from_step`, or null), as it already does for ingredients (`from_ref`). It is kept with the version, for photos that arrive later.
- **Each old step goes to at most one new step:**
  - The same text wins, if it occurs once in both versions. Otherwise `from_step` decides.
  - If several new steps name the same old one, the first gets its photos.
  - A number that doesn't exist counts as null.
- **No such step any more:** the photo goes to **Other photos** under the steps. It is never deleted by itself.
- **Restoring an older version** brings back its places. Photos added since then go to the step with the same text, else to Other photos.
- **A photo that arrives late** names the version and step it was taken for; the server follows it from there to the newest version.
- **At the same time as a change:** adding, moving and deleting lock the variant first, as saving a version does, so a photo added while the AI works isn't missed.
- **Moving** works in the newest version only, and not to a full step. Older versions keep their places.
- **A new variant** gets the photos of steps whose text is unchanged; the others may show another dish. The same for a cooking adapted to what you bought ([#58](https://github.com/traista-eugen/merinde/issues/58)).

## 3. Storage

### On the phone

- **Before sending:** turned upright, at most 2048 px on the long side, JPEG in sRGB, without metadata (place, time, phone). About 0.6 MB each (estimate).
- **Without internet:** the photo is shown at once with "Waiting to be sent" and goes when there is a connection, also after a restart. The phone keeps its copy until the photo is in its place on the server, and sends it again if it's gone by then. It tries again after 20 seconds, then twice as long each time up to an hour, and when the connection comes back or the app opens; never before the server's `Retry-After`. A photo that keeps failing holds up no other. After `no_space` in an hour, or at "Try again".
- **Which cover a new one replaces** is what was there when the person began to choose, not when they tapped "Use photo".
- **The answer got lost:** the phone notes before it asks that the photo may be on the server. Taking it back then puts the one before back there too, and the next photo replaces either. A step photo taken back is deleted there.
- **The list of waiting photos** outlives updates: new fields are optional. A list that can't be read is put aside, and no picture is erased until a version can read it, or the person signs out.
- **Waiting photos** belong to one person and household, like unsent ticks. They lie in the app's own folder, not in the cache, and stay when the session ends by itself. Signing out by choice first says how many aren't sent.
- **Photos already seen** are kept on the phone (up to 200 MB, those seen longest ago go first), as long as a recipe shows them, and erased at sign-out and when leaving the household. Answers are `no-store`, so iOS keeps no second copy.

### On the server

- **`POST /v1/photos`:** one JPEG, at most 4 MB, with an id made on the phone, so sending it again makes no second one. The server reads the size in pixels before decoding, refuses anything that isn't a JPEG or is larger than 2048 px, writes it anew without metadata, and makes a 400 px copy for lists. Details: [api.md](api.md#photos).
- **Refused too:** a picture that only its metadata turns (the phone sends it upright), and progressive JPEG, which takes four times the memory and can take minutes to decode.
- **Limits:** uploads get 2 minutes to arrive, instead of the 15 seconds of other requests. Only one is decoded at a time, once it has arrived, because of the memory. One person can send 2 at once.
- **No limit on the number of photos** per person or household yet. That is accepted while only invited people use the app: someone could fill the disk up to the last 3 GB. **It needs one before anyone outside does.**
- **`GET /v1/photos/{id}`** and `?size=small`: only with a signed-in session. Another household's photo and an unknown id get the same answer, `gone`. There are no public links.
- **On disk:** `photos/<household>/<id>.jpg` ([backend.md](backend.md#photos)). The file is there before its row. The container is read-only, so it gets this one folder, also for half-written files.

| Table | Holds |
|-------|-------|
| `photo` (built) | `id`, `household_id`, `kind` (only recipe so far), size in bytes and pixels, who and when |
| `recipe_photo` (built) | `photo_id`, `recipe_id`, `caption` |
| `recipe_photo_place` (built) | `photo_id`, `recipe_version_id`, `step` (from 1, null = Other photos), order |
| `recipe_version` | `from_steps`: for each step the old one it was, from its text and `from_step`. `restored_from`: the number of the version it brings back |
| `recipe`, `recipe_variant` | `cover_photo_id`, null = none of its own |

- All have `household_id`, with the same access rules and composite foreign keys as the other household tables.
- The key of `photo` is `(household_id, id)`: with the id alone, a taken one would show that another household has it.
- Receipts keep no photo ([0014](decisions/0014-what-receipts-share.md)), so they don't use this.
- **Deleting** a photo or household removes the rows, and from then on nobody can open the photo. Those of a deleted recipe or variant go with the hourly look below. The files go later.
- **Unused** is a photo that no version and no cover names, such as one of a deleted variant. The program looks every hour and deletes its row once the photo was sent more than a day ago.
- **Live updates:** a photo is a change of the recipe, so other phones load it.
- **Triggers carry the photos over,** on every insert into `recipe_version`. So whatever saves a version, also something built later, can't forget them.

### How something new shows photos

Recipes do it in `20261231230000_recipe_photos.sql`. All in the migration that adds the table or column:

1. **Point to the photo** with `foreign key (photo_id, household_id) references public.photo (id, household_id) on delete cascade`, or for a cover `on delete set null (cover_photo_id)`.
2. **Replace `private.photo_is_used(one public.photo)`** so that it says true or false for your `kind`, and null for all others. Null means "nobody can say", and the photo stays. Keep what it says for the other kinds. **A place it forgets loses its photos after a day.**
3. **A new kind** also goes into the check on `photo.kind` and into `addPhoto`.

- **Moving a photo is one transaction.** Its age counts from when it was sent, so an old photo that has no place for a moment may be deleted in it.
- **Putting a deleted photo in its place** fails on the foreign key: answer `gone`, and the phone sends the photo again.
- **The app sends one photo at a time,** and keeps trying after `unavailable`. Each person has 2 places, and a lost connection can hold one for up to 2 minutes.
- `photo` itself sends no live update. Tables that show photos need the triggers.

### Space and backup

- **Space:** 1,000 photos are about 0.6 GB, and as much again in the backup (estimate).
- **Limit:** when less than 3 GB is free, new photos are refused (`no_space`) and keep waiting on the phone; the admin website says so. Everything else keeps working.
- **Backup:** a photo never changes, so each is encrypted once and copied once, instead of being in all 14 nightly files. The database is dumped first, then the photos it names are copied, so none is missing. The backup counts as made only when both are done.
- **Which photos a backup needs:** the server can't read its own backups, so a plain list of photos lies next to each `merinde-…` and `aside-…` file. A photo leaves the backup when no list names it any more.
- **The photos have a key of their own,** which stays the same on a server and is inside every backup. So a new backup key, by `new-key` or a restore, changes nothing for them ([0012](decisions/0012-one-server-installed-by-a-script.md)). The file's name says which key it needs.
- **Files are removed only by `merinde backup`,** after the new backup is made, and not before they are a day old. Never while an update or restore is under way, or while an older database isn't saved yet: going back would find its photos gone. Saving an `aside-…` file saves its photos too.
- **`fetch-backup.sh`** first looks which backups there are, then copies the photos they name that the Mac doesn't have yet, and those database files last, each with its list. So a backup made meanwhile waits for the next time, and one the server deletes meanwhile is skipped. It deletes a photo there only when no list there names it, and none at all while a list is lost.
- **Restore** takes the photos from the folder next to the backup file, and from the server's own backups and photo folder. For a new server they have to be copied too ([server.md](server.md#restore-a-backup)). It checks that there is room, and puts them in place before the databases are swapped. It says how many are missing and asks before it goes on; their rows stay. To add them later the same backup has to be restored again, and what was entered since goes aside.

## Privacy

- Photos are seen by the household only and are never sent to an AI provider.
- Metadata is removed twice, on the phone and on the server, so no photo tells where you live.
- "Share" on a recipe sends the text without photos.

## Edge cases

| Case | Behaviour |
|------|-----------|
| Two people add a photo at the same time | Both stay |
| The recipe is changed while a photo is waiting to be sent | The photo goes to that step if it's still there, else to Other photos |
| The recipe is changed while the camera is open | The photo is for the step the camera was opened on |
| Someone deletes or moves a photo while a question about it is open | The question closes. An answer never counts for the photo that shows next |
| Someone deletes a step photo whose answer got lost on the phone that added it | It isn't sent again, if a recipe showed it or it was sent in the last 20 hours. Later nobody can tell, and it is sent again rather than lost |
| A photo sent late finds its step full, or the variant at 60 | It goes to Other photos, also above the limit; it is never dropped |
| A new cover sent late, and meanwhile someone chose another | Theirs stays (`changed`): it would be deleted a day later. The app asks |
| "Only from this variant", and no other variant and no other cover shows it | Refused (`changed`), also when someone takes it off the other one at the same moment: it would be deleted a day later |
| A new cover is taken back while it is being sent | The one before comes back, on the server too. None only if someone deleted it meanwhile |
| The recipe or variant is deleted before the photo is sent | The photo is dropped, and the app says so. The delete question counts it, "Sign out" no longer does |
| No access to the camera | The library still works; it needs no permission |
| HEIC, screenshots, panoramas | Turned into JPEG on the phone; very long ones are scaled down |
| Someone leaves the household | Their photos stay with the recipe, as the recipe itself does |

## Later

- A photo each time you cook it, with the date, to compare.
- Asking the AI "does this look done?". It would send a photo to a provider, so only when asked.
- Short videos.
- A generated cover for recipes without a photo ([brainstorm.md](brainstorm.md)).

## Tests

- **Access:** another household, someone who left, no session, a guessed id: never a photo, and never a hint that it exists; no path from outside ever reaches the disk.
- **Upload:** sent twice, cut off, not a JPEG, too large, a huge picture in a small file, metadata gone, disk nearly full.
- **Carrying over:** step reworded, moved, split, removed; two steps with the same text; restore with newer photos; new variant; a photo sent two versions late, or while the AI works; `from_step` missing or wrong.
- **Files:** each way of deleting, and the nightly clean-up; a crash between file and row.
- **Backup:** a photo is copied once; a new key; deleted, then the update goes back; restore over newer photos; restore on a new server; one missing.
- **App:** no internet, a restart while waiting, sign-out, another person on the same phone, VoiceOver, largest text.

## Open question

- **Is 2048 px enough?** Compare on a real iPhone, zoomed in.

Screens: [design/recipes.md](design/recipes.md#photos) ([#119](https://github.com/traista-eugen/merinde/issues/119)).
