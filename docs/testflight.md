# The app on your phones

Through TestFlight, Apple's app for test versions. A cable only once, and new versions arrive by themselves. Needs the paid Apple Developer Program: $99 a year ([#25](https://github.com/traista-eugen/merinde/issues/25)).

You need your own server first ([server.md](server.md)): a phone can't reach one that runs on the Mac.

## 1. The account (once)

1. Turn on two-factor authentication for **your own** Apple Account, not one of a company.
2. Install Apple's **Apple Developer** app on your iPhone. Account → Enroll Now, as an **Individual**, with your legal name and address. Have your passport or ID card ready, and do all of it on the same phone. If the app doesn't offer it, use [developer.apple.com/programs/enroll](https://developer.apple.com/programs/enroll/).
3. Pay. In the app it's a subscription that renews every year until you cancel it. Apple writes when it's approved.

**On every Apple page below, look at the top right first: no company's name may show there, only yours.** Click it to switch. An app registered under a company belongs to the company, and its ID can't be used again elsewhere.

## 2. The Mac (once)

1. Xcode → Settings → Accounts: add that Apple Account.
2. On [developer.apple.com/account](https://developer.apple.com/account), Membership details: it must say **Individual**. Copy the **Team ID**, 10 letters and digits.
3. Connect your iPhone to the Mac by cable. Xcode → Window → Devices and Simulators → your iPhone: copy its **Identifier**. Then [Devices](https://developer.apple.com/account/resources/devices/list) → +: iOS, a name, that identifier. Apple signs nothing for an account without a phone.
4. In the folder with this project, run `git switch main && git pull`. Then in `ios/Config/Local.xcconfig` (copy it from `Local.xcconfig.example` if it isn't there):

```
MERINDE_SERVER = https:/$()/api.example.org
DEVELOPMENT_TEAM = ABCDE12345
```

## 3. The app at Apple (once)

1. [Identifiers](https://developer.apple.com/account/resources/identifiers/list) → + → App IDs → App. Description "Merinde", Bundle ID **explicit** `app.merinde.ios`, tick **Sign in with Apple**, Register. No company name top right?
2. [App Store Connect](https://appstoreconnect.apple.com) → Apps → + → New App: iOS, a name nobody else has (such as "Merinde Family"; the phone still shows "Merinde"), language, that bundle ID, SKU `merinde`. No company name here either. This doesn't put it in the App Store.
3. Users and Access → +: add the other people with their own Apple Account's email, role **Developer**, only for this app. They accept the invitation in the email within 3 days; after that, send it again.
4. The app → TestFlight → Internal Testing → +: a group "Family" with everyone who has accepted, and automatic distribution on.

The timers on the Lock Screen are a small app of their own inside, `app.merinde.ios.live`. Xcode registers that one by itself with the first upload.

`app.merinde.ios` is taken? Pick another, and put `.live` after it for the second one. It has to be changed in the Xcode project, committed, and told to the server ([Sign in with Apple](architecture.md#before-sign-in-with-apple-works)).

## 4. Each new version

In the folder with this project, the one with your `Local.xcconfig`:

```bash
git switch main && git pull && scripts/testflight.sh
```

It checks the server and that this is the newest version, builds, and sends. On each phone: install **TestFlight** from the App Store, accept the invitation, tap Install. Later versions come by themselves if automatic updates are on in TestFlight.

- **A version works for 90 days.** Send a new one before that, also when nothing changed.
- **Update the server first,** then the app.
- **Will it build at all?** `scripts/testflight.sh --check` needs no account and sends nothing.
