# The app on your phones

Through TestFlight, Apple's app for test versions. No cable, and new versions arrive by themselves. Needs the paid Apple Developer Program: $99 a year ([#25](https://github.com/traista-eugen/merinde/issues/25)).

You need your own server first ([server.md](server.md)): a phone can't reach one that runs on the Mac.

## 1. The account (once)

1. Turn on two-factor authentication for **your own** Apple Account, not one of a company.
2. Install Apple's **Apple Developer** app on your iPhone. Account → Enroll Now, as an **Individual**, with your legal name and address. Have an ID card or driver's licence ready, and do all of it on the same phone. If the app doesn't offer it, use [developer.apple.com/programs/enroll](https://developer.apple.com/programs/enroll/).
3. Pay the year. Apple writes when it's approved.

## 2. The Mac (once)

1. Xcode → Settings → Accounts: add that Apple Account.
2. On [developer.apple.com/account](https://developer.apple.com/account), Membership details: copy the **Team ID**, 10 letters and digits.
3. In `ios/Config/Local.xcconfig` (copy it from `Local.xcconfig.example` if it isn't there):

```
MERINDE_SERVER = https:/$()/api.example.org
DEVELOPMENT_TEAM = ABCDE12345
```

If Xcode also knows a company's team, make sure this isn't its ID: the app would belong to the company.

## 3. The app at Apple (once)

1. [Identifiers](https://developer.apple.com/account/resources/identifiers/list) → + → App IDs → App. Description "Merinde", Bundle ID **explicit** `app.merinde.ios`, tick **Sign in with Apple**, Register.
2. [App Store Connect](https://appstoreconnect.apple.com) → Apps → + → New App: iOS, a name nobody else has (such as "Merinde Family"; the phone still shows "Merinde"), language, that bundle ID, SKU `merinde`. This doesn't put it in the App Store.
3. Users and Access → +: add the other people with their own Apple Account's email, role **Developer**, only for this app. They accept the invitation in the email.
4. The app → TestFlight → Internal Testing → +: a group "Family" with everyone in it, and automatic distribution on.

`app.merinde.ios` is taken? Pick another, change it in the Xcode project, and tell the server ([Sign in with Apple](architecture.md#before-sign-in-with-apple-works)).

## 4. Each new version

```bash
scripts/testflight.sh
```

It checks the server, builds, and sends. On each phone: install **TestFlight** from the App Store, accept the invitation, tap Install. Later versions come by themselves if automatic updates are on in TestFlight.

- **A version works for 90 days.** Send a new one before that, also when nothing changed.
- **Update the server first,** then the app.
- **Will it build at all?** `scripts/testflight.sh --check` needs no account and sends nothing.
