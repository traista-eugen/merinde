# Recipe photos

_2026-12-29. In the MVP ([#116](https://github.com/traista-eugen/merinde/issues/116), [#117](https://github.com/traista-eugen/merinde/issues/117), [#118](https://github.com/traista-eugen/merinde/issues/118)). Nothing here is built. Today a recipe has a cover colour and the dish's initial._

Your own photos: one on the recipe, and as many as you need on its steps, to see next time how it should look at each stage.

| Part | What | Needs |
|------|------|-------|
| 1 ([#117](https://github.com/traista-eugen/merinde/issues/117)) | Your photo on a recipe | Storage ([#116](https://github.com/traista-eugen/merinde/issues/116)) |
| 2 ([#118](https://github.com/traista-eugen/merinde/issues/118)) | Photos on the steps | Storage; in cooking mode once that is built ([#112](https://github.com/traista-eugen/merinde/issues/112)) |
| 3 ([#116](https://github.com/traista-eugen/merinde/issues/116)) | Storage on our server; built first, and used by receipts too ([#16](https://github.com/traista-eugen/merinde/issues/16)) | Our own server ([#92](https://github.com/traista-eugen/merinde/issues/92)) |

## 1. Your photo on a recipe

- **Where it shows:** the recipe's header, the recipe list, the plan. Without a photo everything stays as today, with the cover colour. A dark gradient keeps the title readable on any photo.
- **Adding:** tap the header → Take photo or Choose from library → crop → done. "Cooked it" also offers "Take a photo of the dish".
- **Variants:** a variant shows its own photo, else the recipe's.
- **Not touched by the AI:** a change makes a new version, and the photo stays.

## 2. Photos on the steps

- **Adding:** a camera button on each step, on the recipe page and in cooking mode. Up to 5 per step and 60 per recipe, each with an optional caption ("this brown, not darker").
- **Looking:** small tiles under the step; a tap opens them full screen, with zoom and swiping.
- **Moving and deleting:** from the full-screen view. Deleting asks first, because it's for everyone and can't be undone.

### When the recipe changes

An AI change can reword, add, remove or reorder steps, so a step's number isn't enough to find it again.

- **Each version has its own list** of which photo is on which step, so the history shows an older version with its own photos, and restoring brings them back.
- **On a new version the server carries them over.** The model says for each new step which old step it was (`from_step`, or null), as it already does for ingredients (`from_ref`). A step with exactly the same text keeps its photos whatever the model says.
- **No such step any more:** the photo goes to **Other photos** under the steps. It is never deleted by itself.
- **A new variant** gets the photos of steps whose text is unchanged; the others may show another dish.

## 3. Storage

### On the phone

- **Before sending:** turned upright, at most 2048 px on the long side, JPEG, without metadata (place, time, phone). About 0.6 MB each (estimate).
- **Without internet:** the photo is shown at once with "Waiting to be sent" and goes when there is a connection, also after a restart. Waiting photos belong to one person and household, like unsent ticks.
- **Photos already seen** are kept on the phone (up to 200 MB) and erased at sign-out.

### On the server

- **`POST /v1/photos`:** one JPEG, at most 4 MB, with an id made on the phone, so sending it again makes no second one. The server decodes it, refuses anything that isn't a JPEG or is larger than 2048 px, writes it anew without metadata, and makes a 400 px copy for lists. One at a time, because of the memory.
- **`GET /v1/photos/{id}`** and `?size=small`: only with a signed-in session of that household; anything else is `not_found`. There are no public links.
- **On disk:** `photos/<household>/<id>.jpg`, as planned in [backend.md](backend.md#the-rest).

| Table | Holds |
|-------|-------|
| `photo` | `id`, `household_id`, `kind` (recipe; receipt later), size in bytes and pixels, who and when |
| `recipe_photo` | `photo_id`, `recipe_id`, `caption` |
| `recipe_photo_place` | `photo_id`, `recipe_version_id`, `step` (null = Other photos), order |
| `recipe`, `recipe_variant` | a new column `cover_photo_id`, null = none of its own |

- Same access rules and composite foreign keys as the other household tables.
- **Deleting** a photo, recipe or household deletes the rows first, then the files. A nightly clean-up removes files without a row, and photos sent but never used, once they are a day old.
- **Live updates:** a photo is a change of the recipe, so other phones load it.

### Space and backup

- **Space:** 1,000 photos are about 0.6 GB, and as much again in the backup (estimate).
- **Limit:** when less than 3 GB is free, new photos are refused (`no_space`) and the admin website says so. Everything else keeps working.
- **Backup:** a photo never changes, so each is encrypted once and copied once, instead of being in all 14 nightly files. The database's backup says which photos belong to it. One deleted in the app leaves the backup 14 days later.
- **`fetch-backup.sh`** copies only the photos the Mac doesn't have yet.
- **Restore** puts back the photos the backup names, and says how many are missing.

## Privacy

- Photos are seen by the household only and are never sent to an AI provider.
- Metadata is removed twice, on the phone and on the server, so no photo tells where you live.
- "Share" on a recipe sends the text without photos.

## Edge cases

| Case | Behaviour |
|------|-----------|
| Two people add a photo at the same time | Both stay |
| The recipe is changed while a photo is waiting to be sent | The photo goes to that step if it's still there, else to Other photos |
| The recipe is deleted before the photo is sent | The photo is dropped, and the app says so |
| No access to the camera | The library still works; it needs no permission |
| HEIC, screenshots, panoramas | Turned into JPEG on the phone; very long ones are scaled down |
| Someone leaves the household | Their photos stay with the recipe, as the recipe itself does |

## Later

- A photo each time you cook it, with the date, to compare.
- Asking the AI "does this look done?". It would send a photo to a provider, so only when asked.
- Short videos.
- A generated cover for recipes without a photo ([brainstorm.md](brainstorm.md)).

## Tests

- **Access:** another household, someone who left, no session, a guessed id: all `not_found`; no path from outside ever reaches the disk.
- **Upload:** sent twice, cut off, not a JPEG, too large, a huge picture in a small file, metadata gone, disk nearly full.
- **Carrying over:** step reworded, moved, split, removed; restore; new variant; the model's answer missing or wrong.
- **Files:** each way of deleting, and the nightly clean-up; a crash between row and file.
- **Backup:** a photo is copied once; restore on a new server; one missing.
- **App:** no internet, a restart while waiting, sign-out, another person on the same phone, VoiceOver, largest text.

## Open questions

1. **Is 2048 px enough?** Compare on a real iPhone, zoomed in.
2. **Should a step photo also be usable as the recipe's cover?** Probably yes, from the full-screen view.

Screens: [#119](https://github.com/traista-eugen/merinde/issues/119).
