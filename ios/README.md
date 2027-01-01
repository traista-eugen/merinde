# Merinde for iOS

SwiftUI, iOS 17 or newer, iPhone only. Built with Xcode 26 or newer (dictation uses the iOS 26 SDK). No packages: only Apple's frameworks.

## Run it

1. `cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig` and set `MERINDE_SERVER`: an `https` address, or `http` only for this Mac, without a path. It is the only one the simulator needs, and no key belongs in the app. Without it the app opens a "Backend not configured" screen instead of crashing.
2. For a server on this Mac: [server/README.md](../server/README.md#run-it-locally), then an account with `merinde user add`, since the app has no sign-up while accounts are closed. `cmd/fakeai` stands in for the AI.
3. Open `ios/Merinde.xcodeproj` and run the `Merinde` scheme, or from the command line:

```bash
xcodebuild build -project ios/Merinde.xcodeproj -scheme Merinde \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGN_IDENTITY=-
```

`CODE_SIGN_IDENTITY=-` signs it for this Mac only, no team needed. Don't run a build made with `CODE_SIGNING_ALLOWED=NO` (as the check script makes): it can't use the Keychain, so signing in seems to work and every request after it fails.

To try the screens without a backend, start a debug build on made-up data (`SampleMode`), for example in Romanian:

```bash
xcrun simctl launch --terminate-running-process booted app.merinde.ios -sample signed-in -AppleLanguages "(ro)"
```

`-sample` takes `signed-out`, `no-household` or `signed-in`; `-sampleTab list` opens that tab. `-sampleOffline YES` opens the list as the last start left it, without internet. With `-sampleLive YES` Ioana adds and ticks something on the list after a few seconds. On made-up data nothing is written by AI; words in a recipe request pick the outcome (`PreviewRecipeService`):

| Request contains | You get |
|------------------|---------|
| `nuts`, `nuci` | A recipe with an allergy conflict, not saved |
| `kiwi` | A saved recipe with an allergy the app couldn't check |
| `fail` | "Couldn't write this recipe" |
| `garbled` | "That didn't come out right" |
| anything else | A saved recipe |

In the change bar of a saved recipe, `nuts` or `nuci` breaks Mihai's allergy, `someone` was changed by someone else meanwhile, `fail` fails, and anything else makes a new version. New variants start their conflict with `with nuts` or `cu nuci`.

The bean stew and the trout have no step times yet. "Add step times" works on the stew; on the trout it fails the first time.

In the pantry's Update pantry (`PreviewPantryService`), a list is split at its commas:

| List contains | You get |
|---------------|---------|
| `out of …`, `nu mai avem …`; `threw away …`, `am aruncat …`; `only …`, `doar …` | Used up; thrown away; a new amount |
| `sour cream`, `smântână` | An unsure match ("Which one?") |
| `0 g butter` | An item that can't be saved until it's fixed |
| `fail` | "Couldn't read that" |
| `nothing` | "No food found" |

Any photo is read as the same receipt from Lidl (`PreviewReceiptService`). `-sampleReceipt` picks what happens: `fail` (can't be read, once), `other` (isn't a receipt, once), `old` (two years ago), `twin` (looks like a saved one), `product` (a product is gone when saving, once) or `offline` (can't be sent). The simulator has no camera: choose photos from its library.

Planning works too. `-samplePlan` picks how it ends: `fail`, `nuts` (one meal breaks an allergy), `someone` (changed a meal meanwhile), `half` (two meals aren't planned), `rest` (one meal is left out, and a long plan stops after its first part, once), `refused` (the first part is refused, once) or `separate` (Ioana has her own dish at a dinner that is planned already). Mihai has a large portion there. `-sampleGoal 2000` starts with that daily calorie goal, also with `no-household`; `-sampleGoal fail` can't read it.

Photos work too: the simulator has no camera, so a drawn dish stands in for it. `-samplePhotos` picks how sending ends: `waiting` (no internet), `full` (the server has no room, once per photo), `refused` or `someone` (chose another cover meanwhile, once).

The microphone is made up too. `-speech-file <path to an audio file>` plays a recording into the real recogniser instead. The simulator has no speech models, so there it ends in "This iPhone can't turn your language into text"; real dictation needs a device.

Run the unit tests and the check for missing Romanian texts (and post `local/ios` on the pushed commit) with `scripts/check-ios.sh [--post]`.

## Working on it

**Code**

- Every backend call is behind a service protocol with three implementations: the real one, a sample one (`Preview…Service`) and a test fake. A new call needs all three.
- Models outlive their screens and are shared. After every `await` they compare `resetCount` (someone signed out: drop the answer) and `changeCount` (something was edited meanwhile: read again). A new model also needs a `reset()` in `RootView`'s signed-out branch, and a place in `MerindeApp` and `PreviewEnvironment`.
- **What is final:** only an answer with one of the server's codes and status 400, 403, 404 or 409 (`APIError.refused`). After anything else keep what wasn't saved and send the same request again, with the same id.
- **A request to the AI** is an `AICall`: made at the tap, sent again with the same id and the same body until there is an answer. Changed words, or Stop, need a new one.
- **Whether a recipe is safe** is the server's answer (`checks` in every version). The app only decides whose results count; it has no rules of its own.
- iOS 17 is the minimum, and the compiler only complains for some newer API. For example, `Color.mix` needs iOS 18.
- A button pinned above the tab bar sets `ToastCenter.lift` to its height, so toasts go over it.

**Strings**

- `scripts/check-ios-strings.py` reads the strings of the last successful build, so build first; when builds for two processors left theirs, the newest counts. Plurals need `one`, `few` and `other` in Romanian, each with the number.
- "s‑a" and "să‑i" take the hyphen that doesn't break (U+2011) in Romanian texts, or a line ends in "s-". The same script checks it. It looks the same, and the Romanian voice on the Mac reads it the same.

**Simulator**

- To test against a real backend, sign the build with `CODE_SIGN_IDENTITY=-` in its own `-derivedDataPath`, or the check script's unsigned build replaces it.
- The first tap after launch or after signing in is sometimes ignored (iOS checks whether to save the password). Look before you tap again.
- Look at a new screen three ways: English dark, Romanian light, and Romanian at the largest text size (`xcrun simctl ui booted content_size accessibility-extra-extra-extra-large`).
- **Lock Screen and Dynamic Island:** sign the build with `CODE_SIGN_IDENTITY=-`. iOS starts the app without its launch arguments for a button there, so keep made-up data on with `xcrun simctl spawn booted defaults write app.merinde.ios sample signed-in`. Right after installing, the buttons do nothing for up to a minute, until iOS has read them.
- **Alarms:** test them on iOS 26: the simulator of iOS 27.0 refuses them without asking. "+1 min" on the alarm itself does nothing in a build without a team; the one on the Lock Screen works.
- On a 16 GB Mac, don't run a build next to the simulator and the local server.

## Layout

| Path | What |
|------|------|
| `Merinde/` | App code, a folder-synced group: new files are picked up without editing `project.pbxproj` |
| `Merinde/App/` | Root view, tabs, `AppTab` |
| `Merinde/API/` | The way to the server: `APIClient` (one per app), `Session` (who is signed in, in the Keychain), `APIError`, `AICall`, `EventStream` (live updates) |
| `Merinde/Auth/` | Sign-in screen, `AuthModel`, `AuthService` (protocol) and `APIAuthService` |
| `Merinde/Household/` | Create, join and invite: `HouseholdModel`, `HouseholdService` (protocol) and `APIHouseholdService`, `InviteCode` and `InviteLink`, the setup screen, the Household sheet and each member's diets and allergies (`MemberNeeds`) |
| `Merinde/Features/<Tab>/` | One folder per tab; each feature builds in its own folder |
| `Merinde/Features/Recipes/` | `RecipesModel` (list, and the recipes being written), `RecipeService` (protocol) with its real and sample implementations, `AllergyCheck` (shows the server's checks), the list, the New recipe sheet, the recipe page, its history and the change bar |
| `Merinde/Features/Recipes/RecipeStock.swift` | What the pantry has of a recipe, with `KitchenMeasure` (units), `PlateWeight` (about how many grams a serving has), `PantryCard` and the Cooked it sheet |
| `Merinde/Features/Reminders/` | Reminders as local notifications: `ReminderPlan` (food that expires), `StartReminders` (when to start cooking), `RemindersModel`, the settings and the Use soon screen |
| `Merinde/Features/Cooking/` | Cooking mode: `Cooking` (the state kept on the phone: recipe, step, timers), `CookingTimer`, `CookingModel` (one recipe at a time, resume, Cooked it), the screen and its end |
| `Merinde/Features/Cooking/Live/` | Outside the app: `CookingActivity` (what the Lock Screen shows) and `CookingIntents` (its buttons), both also in the extension; `LiveCooking` and `TimerAlarms` with their protocols |
| `MerindeLive/` | The widget extension: the Lock Screen and Dynamic Island. It has no strings and no logic: the app writes every text |
| `Merinde/Features/Plan/` | `PlanModel` (the plan, planning with AI, changes and Undo), `MealTable` (who eats what at a meal), `KeepApart` (its warnings), `PlanStock` (missing food per dish), `PlanService` (protocol) with its real and sample implementations, the plan, its setup and sheets |
| `Merinde/Features/Pantry/` | `PantryModel` (list, edits, corrections, undo) and `QuickAddModel` (one Update pantry sheet), `PantryService` (protocol) with its real and sample implementations, the list, the item page, the Update pantry sheet and the review screen, `PantryMatch` (which food a name means) |
| `Merinde/Features/List/` | `ShoppingListModel` (rows, unsent ticks, adding), `ShoppingListService` (protocol) with its real and sample implementations, the list |
| `Merinde/Features/Receipts/` | `ReceiptsModel` (one scan, receipts that aren't saved yet, the saved ones), `ReceiptDraft` and `ReceiptLine` (what correcting does), `ReceiptPhoto` (a photo as the backend takes it), `ReceiptService` (protocol) with its real and sample implementations, the sheet from camera to Save and the saved receipt |
| `Merinde/Features/Spending/` | The Spending tab |
| `Merinde/Shared/Photos/` | `PhotosModel` (what waits, sending, pictures), `PhotoService`, `PhotoFiles` (on the phone), `PhotoJPEG` (any picture as the JPEG the server takes), `PhotoTaking` (camera or library, then placing), `PhotoView` |
| `Merinde/Shared/Dictation/` | Speech to text on the phone: `Dictation` (state), `SpeechListener` (protocol) and the system one, `MicButton` |
| `Merinde/Shared/` | Pieces every tab uses: `TabRootScaffold`, appearance, pills and initials (`Components`), toasts, `Connectivity`, `LiveUpdates` (what others change), `PhoneStore` (files for offline use), amounts and units (`Amount`), money (`Money`: whole bani or cents), AI failures (`AIFailure`), `Allergen`, dates sent to the backend (`Day`) |
| `Merinde/AppIcon.icon` | The [app icon](../docs/design/brand.md); open it in Icon Composer |
| `Merinde/Assets.xcassets` | Colour sets from the [design system](../docs/design/design-system.md#colour) |
| `Merinde/Localizable.xcstrings` | English and Romanian strings ([0006](../docs/decisions/0006-app-languages.md)); every user-facing string goes here, except the permission texts in `InfoPlist.xcstrings` |
| `MerindeTests/` | Unit tests. Logic goes in plain Swift types (like `AuthModel`) so it can be tested without UI |
| `Config/` | `Shared.xcconfig`, `Info.plist`, entitlements. `Local.xcconfig` is git-ignored |

## Auth

- **Email and password:** the server answers with one token. `Session` keeps it in the Keychain, on this iPhone only and not in backups, so it survives restarts.
- **Sign-up is hidden** while accounts are closed ([backend.md](../docs/backend.md#accounts)).
- **When the server ends the session** (401 `not_signed_in`), the sign-in screen says so. What isn't sent yet stays on the phone for the same person; a tapped sign-out removes it.
- **Sign in with Apple** sends Apple's ID token and the raw nonce to the server. It needs the paid Apple Developer Program ([#25](https://github.com/traista-eugen/merinde/issues/25)) and a real team in Signing; until then the button shows but sign-in fails with a message.
- For a real iPhone, set `DEVELOPMENT_TEAM` in `Local.xcconfig`; simulator builds don't need one.

## On your phones

[docs/testflight.md](../docs/testflight.md): the Apple account, then `scripts/testflight.sh` for each new version. `PrivacyInfo.xcprivacy` tells Apple what the app keeps; add to it when the app collects something new or uses another API that needs a reason.
