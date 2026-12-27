# Merinde for iOS

SwiftUI, iOS 17 or newer, iPhone only. Built with Xcode 16.3 or newer (the Supabase SDK needs Swift tools 6.1).

## Run it

1. `cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig` and fill in the Supabase URL and the **publishable (anon) key**. Never use the secret or service-role key in the app. Without these the app opens a "Backend not configured" screen instead of crashing.
2. Open `ios/Merinde.xcodeproj` and run the `Merinde` scheme, or from the command line:

```bash
xcodebuild build -project ios/Merinde.xcodeproj -scheme Merinde \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGN_IDENTITY=-
```

`CODE_SIGN_IDENTITY=-` signs it for this Mac only, no team needed. Don't run a build made with `CODE_SIGNING_ALLOWED=NO` (as the check script makes): it can't use the Keychain, so signing in seems to work and every request after it fails.

To try the screens without a backend, start a debug build on made-up data (`SampleMode`), for example in Romanian:

```bash
xcrun simctl launch --terminate-running-process booted app.merinde.ios -sample signed-in -AppleLanguages "(ro)"
```

`-sample` takes `signed-out`, `no-household` or `signed-in`.

Run the unit tests (and post `local/ios` on the pushed commit) with `scripts/check-ios.sh [--post]`.

## Layout

| Path | What |
|------|------|
| `Merinde/` | App code, a folder-synced group: new files are picked up without editing `project.pbxproj` |
| `Merinde/App/` | Root view, tabs, `AppTab` |
| `Merinde/Auth/` | Sign-in screen, `AuthModel`, `AuthService` (protocol) and its Supabase implementation |
| `Merinde/Household/` | Create, join and invite: `HouseholdModel`, `HouseholdService` (protocol) and its Supabase implementation, `InviteCode` and `InviteLink`, the setup screen and the Household sheet |
| `Merinde/Features/<Tab>/` | One folder per tab; each feature builds in its own folder |
| `Merinde/Shared/` | Pieces every tab uses (`TabRootScaffold`, appearance) |
| `Merinde/Assets.xcassets` | Colour sets from the [design system](../docs/design/design-system.md#colour) |
| `Merinde/Localizable.xcstrings` | English and Romanian strings ([0006](../docs/decisions/0006-app-languages.md)); every user-facing string goes here |
| `MerindeTests/` | Unit tests. Logic goes in plain Swift types (like `AuthModel`) so it can be tested without UI |
| `Config/` | `Shared.xcconfig`, `Info.plist`, entitlements. `Local.xcconfig` is git-ignored |

## Auth

- **Email and password** through Supabase Auth; the SDK keeps the session in the Keychain, so it survives restarts.
- **Sign in with Apple** gets an ID token from Apple (with a SHA-256 nonce) and exchanges it with `signInWithIdToken`. It needs the paid Apple Developer Program ([#25](https://github.com/traista-eugen/merinde/issues/25)), a real team in Signing, and the Apple provider enabled in Supabase; until then the button shows but sign-in fails with a message.
- Bundle ID `app.merinde.ios` is a placeholder until the developer account exists. For a real device, pick a Team under Signing & Capabilities; simulator builds don't need one.
- `Package.resolved` pins the package versions; commit it when a package is updated.
