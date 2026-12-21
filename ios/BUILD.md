# Building the TrApp iOS app

- Native SwiftUI, iOS 17+, iPhone only.
- Bundle ID `com.fairco.trap`, Apple team **MetalQuo Kft (5P42US86XL)**.
- The Xcode project is generated from `ios/project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen).
- Dependencies come through Swift Package Manager: firebase-ios-sdk 11 (Auth, Firestore, Functions, Messaging, AppCheck) and GoogleSignIn 8.

> **Never commit secrets.** Keep these out of git: `GoogleService-Info.plist`, `Local.xcconfig`, `.p8` / `.p12` keys, provisioning profiles, `.env`. `ios/.gitignore` already ignores them; check with `git check-ignore -v <file>`.
> Only the user makes Apple, App Store Connect, Firebase-console and payment changes, or they happen on the user's yes.

## 1. Choose where to build

There is no Mac in the current setup, so pick one of these:

| Option | Cost | Good for | Notes |
|---|---|---|---|
| **Xcode Cloud** | 25 compute hours/month included with the Apple Developer Program | TestFlight / App Store builds without a Mac | Setup needs Xcode on a Mac **once**, or the App Store Connect web UI with a connected GitHub repo. Uses `ios/ci_scripts/ci_post_clone.sh`. See §6. |
| **GitHub Actions `macos-26` runner** | Free for public repos. Private repos are billed at the macOS rate (about 10× Linux minutes). | Every-push compile check, manual TestFlight upload | Copy `ios/ci/github-actions-ios.yml` to `.github/workflows/ios.yml`. See §7. |
| **A Mac** (own, borrowed, or rented, e.g. MacinCloud / AWS EC2 Mac) | hardware or rent | Simulator runs, debugging, the first Xcode Cloud setup | Fastest feedback loop. See §2. |

A realistic path:
1. Use GitHub Actions or a rented Mac for the first compile, because this code has never been compiled.
2. Then use Xcode Cloud for TestFlight builds.

## 2. Local build on a Mac

```sh
brew install xcodegen
cd ios
cp TrApp/Config/Local.xcconfig.example TrApp/Config/Local.xcconfig   # then fill in (see §3)
# put GoogleService-Info.plist into TrApp/Config/ (see §3)
xcodegen generate
open TrApp.xcodeproj
```

Choose the **TrApp** scheme and an iPhone simulator, then Run.

- **Xcode:** 26 or newer (App Store Connect accepts only iOS 26 SDK builds since 2026-04-28). The deployment target is iOS 17.
- **Without `GoogleService-Info.plist`:** the project still **compiles**, but the app stops at launch in `FirebaseApp.configure()`.
- **Run again after changes:** run `xcodegen generate` again after changing `project.yml` or adding or removing Swift files.

## 3. Firebase iOS app (by the user)

1. In the Firebase console, open the TrApp project → Project settings → **Add app → iOS**.
   - Bundle ID: `com.fairco.trap`.
   - App Store ID: add it later, once the App Store record exists.
2. Download **`GoogleService-Info.plist`** to `ios/TrApp/Config/`. It is git-ignored.
3. Fill in `Local.xcconfig` from it:
   ```sh
   echo "GOOGLE_REVERSED_CLIENT_ID = $(/usr/libexec/PlistBuddy -c 'Print :REVERSED_CLIENT_ID' TrApp/Config/GoogleService-Info.plist)" > TrApp/Config/Local.xcconfig
   ```
   This becomes the URL scheme that Google Sign-In returns to (`Info.plist` → `CFBundleURLTypes`).
4. **Authentication → Sign-in method:**
   - **Google** is already on (Android). The iOS client ID comes with the plist.
   - **Apple**: turn it on.
     - For native sign-in on iOS no Services ID or key is needed. Firebase checks the Apple identity token for the bundle ID.
     - Add a Services ID and key only if web sign-in with Apple is wanted later.
     - Account deletion revokes the Apple token (`revokeToken(withAuthorizationCode:)`), which the guidelines require.
5. **Apple Developer → Identifiers → `com.fairco.trap`**: turn on these capabilities (Xcode automatic signing usually does it):
   - Sign in with Apple
   - Push Notifications
   - Associated Domains
   - App Attest

## 4. Push notifications: APNs key for FCM (by the user)

FCM delivers to iPhones through APNs, so Firebase needs an APNs auth key:

1. Apple Developer → **Keys** → **+** → enable **Apple Push Notifications service (APNs)** → download `AuthKey_XXXXXXXXXX.p8`.
   - The key can be downloaded **only once**. Keep it in a password manager, never in the repo.
   - One key works for every app of the team. If MetalQuo already has an APNs key, reuse it.
2. Firebase console → Project settings → **Cloud Messaging** → *Apple app configuration* → **APNs Authentication Key** → upload the `.p8` with its Key ID and Team ID `5P42US86XL`.
3. The entitlement `aps-environment` is `development` in `TrApp.entitlements`. Xcode switches it to `production` automatically for App Store / TestFlight exports. One key serves both.

**Test:**
- Install on a **real iPhone**: the simulator gets no remote pushes from FCM.
- Sign in, then check that `users/{uid}.fcmToken` changes to the iPhone's token.
- Send a test message from the Firebase console.

The backend already sends to `users/{uid}.fcmToken`, so **no server change is needed**. One token per user means the last signed-in device gets the pushes. That matches Android today.

## 5. App Check with App Attest

- **Release builds** use `AppAttestProvider` (`AppDelegate.swift`). Debug and simulator builds use `AppCheckDebugProvider`.
- **Firebase console → App Check → Apps → iOS app**:
  - register **App Attest**;
  - Team ID: `5P42US86XL`.
- **Debug token:** on the first Debug run, the Xcode console prints `Firebase App Check debug token: …`. Add it under App Check → *Manage debug tokens*. Treat it as a secret: never commit it, and remove it when no longer needed.
- **Backend:** none of the callables set `enforceAppCheck` today, so App Check does not block anything yet. Before turning enforcement on, make sure both the Android and the iOS release builds send valid tokens. Watch the App Check metrics in the console first.
- **Entitlement:** `com.apple.developer.devicecheck.appattest-environment = production`. App Attest needs a real device. Debug builds bypass it through the debug provider.

## 6. Xcode Cloud (25 h/month)

Xcode Cloud reads the project **from the repo**, so:

1. Run `xcodegen generate` (on a Mac or in the GitHub Actions job).
2. **Commit `ios/TrApp.xcodeproj`** and `ios/TrApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. Neither contains secrets.
   - Commit only on the user's request.
   - Push only the TrApp repo (github.com/ferko1979/trapp), **never** the old trap-firebase-template history.
3. `ios/ci_scripts/ci_post_clone.sh` sits next to the project, where Xcode Cloud expects it. On every build it:
   - writes `GoogleService-Info.plist` from the secret env var `GOOGLE_SERVICE_INFO_PLIST_B64`, then derives `Local.xcconfig` from it;
   - runs `xcodegen generate` again, so `project.yml` stays the source of truth.

   Make it executable before committing: `git update-index --chmod=+x ios/ci_scripts/ci_post_clone.sh`.
4. The one-time workflow setup happens in Xcode (Product → Xcode Cloud → Create Workflow) or in App Store Connect → the app → Xcode Cloud. It needs the App Store Connect app record, which the user creates. Then:
   - connect the GitHub repo;
   - **Environment:** add `GOOGLE_SERVICE_INFO_PLIST_B64` as a **secret**. Get the value with `base64 -i GoogleService-Info.plist` on a Mac, or `[Convert]::ToBase64String([IO.File]::ReadAllBytes("GoogleService-Info.plist"))` in PowerShell;
   - **Actions:** Archive for iOS, then deploy to TestFlight (Internal Testing);
   - **Start condition:** manual, or the main branch with path `ios/**`. Manual saves hours: one archive takes about 10–20 minutes.
5. Xcode Cloud signs with cloud-managed certificates for team 5P42US86XL, and sets the build number automatically (`CI_BUILD_NUMBER`).

## 7. GitHub Actions (alternative or compile check)

`ios/ci/github-actions-ios.yml` has two jobs:

- **`build`** runs on every push under `ios/**`. It builds for the simulator without signing, which is the quickest way to get the first compile errors without a Mac.
- **`testflight`** is manual (`workflow_dispatch`, `upload: true`). It archives, signs automatically with an **App Store Connect API key**, and uploads to TestFlight.

Repo secrets (added by the user in GitHub → Settings → Secrets → Actions):

| Secret | Value |
|---|---|
| `GOOGLE_SERVICE_INFO_PLIST_B64` | base64 of `GoogleService-Info.plist` |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | App Store Connect → Users and Access → Integrations → Team Keys (an existing MetalQuo team key with *App Manager* role can be reused) |
| `ASC_KEY_P8_B64` | base64 of that key's `.p8` |

The workflow deletes the decoded key and plist at the end. Enable it by copying the file to `.github/workflows/ios.yml`. That is a commit, so do it only on the user's request.

## 8. Universal links (invite)

- The app claims `applinks:playtrapnow.web.app` and `webcredentials:playtrapnow.web.app` (`TrApp.entitlements`).
- It handles `https://playtrapnow.web.app/invite?ref=XXXX` in `Session.handle(url:)`. The referral code is saved and claimed after registration, the same as on Android.
- The server side is in `ios/backend-draft/README.md` §3:
  - `apple-app-site-association` goes into `admin-web/public/.well-known/`;
  - `firebase.json` needs a hosting `ignore` change, otherwise `.well-known` is skipped, and a `Content-Type: application/json` header;
  - it only works after a hosting deploy, on the user's yes.
- **Check:** `curl -sI https://playtrapnow.web.app/.well-known/apple-app-site-association` should return 200 and JSON. Apple's CDN can lag up to 24 hours.
  - On a device: Settings → Developer → Universal Links → Diagnostics.
  - Or tap a link in Notes.

## 9. App Store Connect (by the user, or on the user's yes)

1. **New app record:**
   - platform iOS;
   - name "TrApp" (or the available variant);
   - primary language;
   - bundle ID `com.fairco.trap`;
   - SKU, e.g. `trapp-ios`.
   - Then set the numeric Apple ID in `AppInfo.appStoreURL`; it is a placeholder now.
2. **App Privacy:** match `TrApp/Config/PrivacyInfo.xcprivacy`.
   - All collected data is **linked to the user** and used for **App Functionality**: Email, Name, Precise Location, User ID, Customer Support, Purchase History, Other User Content.
   - No tracking. There is no ad SDK in the iOS build.
3. **Age rating:** answer the questionnaire to match the Play rating. The game has user-to-user messaging.
4. **Export compliance:** `ITSAppUsesNonExemptEncryption = NO` is already in `Info.plist` (only standard HTTPS).
5. **In-App Purchases:** see `ios/backend-draft/README.md` §1. In short:
   - Paid Apps agreement, tax and banking;
   - a subscription group with products whose IDs go into each package's new `appStoreProductId` field;
   - the App Store Server Notifications V2 URL.
   - The backend part must be deployed first, on the user's yes.
6. **Review notes:** give a demo account (e-mail + password) and explain that the game needs location (trap placement within a radius). A reviewer is not near real traps, so mention that one is generated on first login (`triggerFirstLoginTrapGen`).
7. **Version gate:** after the backend change (README §2), set `minIosBuild` / `latestIosBuild` in the admin Game Settings. Both are `CFBundleVersion` numbers.

## 9a. iPad (by the user: screenshots)

- The app runs on iPad (`TARGETED_DEVICE_FAMILY "1,2"`), so App Store Connect **requires iPad screenshots**: 13" iPad (2064 × 2752 or 2752 × 2064). Take them in the *iPad Pro 13-inch* simulator: map, inbox (split view with a news item open), subscription, profile.
- iPhone stays portrait; iPad supports all four orientations (`UISupportedInterfaceOrientations~ipad`).

## 10. Strings

`ios/TrApp/Resources/<lang>.lproj` (42 languages) is **generated**. Don't edit it by hand.

1. Android texts: `android/app/src/main/res/values-*/strings.xml`.
2. iOS-only texts (`ios_*`): `ios/tools/make_ios_extra_strings.py`. Every language is required; the script asserts this.
3. Regenerate:
   ```sh
   python ios/tools/make_ios_extra_strings.py
   python ios/tools/android_strings_to_ios.py
   ```
   This also writes `InfoPlist.strings` (localized location-permission text).
4. At runtime, server overrides from `getAppTranslations` win, as on Android.

## 10a. Notification Service Extension

- Target `TrAppNotificationService` (bundle ID `com.fairco.trap.NotificationService`) is embedded in the app. It downloads `fcm_options.image` (or `imageUrl`) of a news / promo push and attaches it.
- Automatic signing creates its App ID. With manual signing / Xcode Cloud the user creates the App ID (no capabilities needed) and lets the profile include it.
- FCM needs `mutable-content: 1` on the APNs payload for the extension to run (the server sends it with an image).

## 10b. Deep links

- Custom scheme `trapp://` (`Info.plist`): `trapp://subscription?code=CODE&packageId=ID` (`coupon=` works too, e.g. the XMAS50 / win-back push CTA `trapp://subscription?coupon=XMAS50`), `trapp://news/ID`, `trapp://map`.
- Universal link `https://playtrapp.com/?code=CODE` (`applinks:playtrapp.com` in `TrApp.entitlements`). The AASA file is in `ios/backend-draft/playtrapp.com/` with upload notes; upload only on the user's yes. Check: `curl -sI https://playtrapp.com/.well-known/apple-app-site-association` → 200, JSON, no redirect.

## 11. Coupons: App Store promotional offers (by the user)

1. App Store Connect → the app → each subscription → **Subscription Prices → Promotional Offers**: one offer per coupon discount tier (e.g. 10 %, 20 %, 50 % for the first period). Put the offer ids into the coupon store-offer settings (`ios` tier → offer id) in the admin.
2. Users and Access → Integrations → **In-App Purchase** → generate a key. Server env (only with the functions deploy, on the user's yes): `APPLE_IAP_KEY_ID`, `APPLE_IAP_ISSUER_ID`, `APPLE_IAP_PRIVATE_KEY` (the `.p8` PEM, as a secret). Never in the repo.
3. Until both exist, `validateCoupon` answers `no_store_offer` / the signature call answers `failed-precondition`, and the app shows a polite message instead of the coupon price.
4. Test in a Sandbox account: redeem a code → old price struck through, new price, reserved until → buy → `verifyAppStorePurchase` settles the reservation.

## 11a. Christmas 2026 (XMAS50) and the annual plan (by the user)

1. App Store Connect: an **annual** auto-renewable subscription per level (duration 1 year) in the same subscription group as the monthly one; its product id goes into the package's `appStoreProductId` (package `duration: "1y"`, same `levelId` as the monthly one, so the app can compute "≈ N months free").
2. On each annual subscription: a **promotional offer**, 50 %, **pay up front, 1 year** (the XMAS50 tier); its id into the coupon store-offer settings (`ios`, 50 % tier).
3. Test (Sandbox): open `trapp://subscription?coupon=XMAS50` → the Yearly tab is selected, old price struck through, 50 % price → buy → `verifyAppStorePurchase`.
4. Store rule: the app never offers gift-code redemption and never points to buying on the website. Gift codes typed in the app get "This code can't be used in the app".

## 11b. Growth features (need device testing)

- Nearby traps: `getNearbyTraps` (map refresh every 20 s / after 100 m). Fallback to the old listener while the callable is missing.
- Rating prompt: `AppStore.requestReview` after the reward / victory card is closed; server switch `ratingPrompt`. In TestFlight the sheet never appears (Apple); in a debug build it always does.
- Invite-friends card (Profile) + friend's code field in the first 7 days. Test: a code with lower-case letters / `_` / `-` must work as typed; `self`, `already_applied`, `paid_already` show their own texts.
- Weekly summary push toggle (Profile → News) via `setWeeklyDigestOptOut`; "Offers by e-mail" toggle via `setNewsletterOptIn` (unverified e-mail → "Verify your e-mail address first").
- App Store verification errors (Sandbox): a purchase made while signed in to another TrApp account → "belongs to another TrApp account", transaction finished; backend unreachable → "taking longer", transaction re-delivered on the next launch.
- Pushes: `news` with `subtype` `win_back` (coupon) / `abandoned_checkout` (no coupon) open the subscription screen; `weekly_digest` opens the map.

## 12. Versioning

- `MARKETING_VERSION` (`1.0.0`) and `CURRENT_PROJECT_VERSION` (`1`) are set in `project.yml`.
- Xcode Cloud and the GitHub workflow override the build number per run.
- Every upload needs a higher build number than the previous one.
