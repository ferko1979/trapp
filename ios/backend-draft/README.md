# iOS backend draft (App Store billing, version gate, universal links)

**Status: draft only.** Nothing here is wired into `backend/` and nothing is deployed.
Applying the patches below, `npm install`, and every `firebase deploy` happen **only after the user says yes**.
Changes in App Store Connect (products, server-notification URL) are made by the user, or with the user's yes.

| File | Goes to | Purpose |
|---|---|---|
| `appStoreBilling.ts` | `backend/functions/src/appStoreBilling.ts` | `verifyAppStorePurchase` (callable) + `appStoreNotifications` (ASSN v2 HTTPS endpoint) |
| `apple-app-site-association` | `backend/admin-web/public/.well-known/apple-app-site-association` | universal links for `https://playtrapnow.web.app/invite?ref=…` |

---

## 1. Functions: App Store billing

The model is `playBilling.ts`:
- each package gets an `appStoreProductId` next to `playProductId`;
- a verified purchase writes `subscriptions`, `payments` and `users/{uid}` (`membership`, `membershipExpiresAt`, `levelId`);
- the gateway is `"app_store"`;
- a refund or expiry calls the same `endMembership` rule.

**Ownership check.** The app buys with `appAccountToken = UUIDv5-style(SHA-256("trapp:" + uid))` (Swift: `StoreService.appAccountToken`). The server recomputes it in `appAccountTokenFor(uid)` and rejects a transaction whose token doesn't match. This is the App Store equivalent of Play's `obfuscatedExternalAccountId`.

**Idempotency.** There is one `appstore_purchases/{originalTransactionId}` document per purchase or subscription chain, and `lastTransactionId` prevents a second grant. Server notifications are de-duplicated in `appstore_notifications/{notificationUUID}`. The app calls `Transaction.finish()` only after `verifyAppStorePurchase` returns, so a failed call is retried by StoreKit on the next launch.

### Steps

1. **`functions/package.json` dependency:** `"@apple/app-store-server-library": "^1.5.0"`.
2. **Apple root certificates.** These are public, not secrets. Put them in `functions/certs/` and make sure they are deployed (they are not under `src/`, so they are picked up from the functions root):
   - `AppleRootCA-G3.cer`
   - `AppleIncRootCertificate.cer`
   - `AppleComputerRootCertificate.cer`

   Download them from https://www.apple.com/certificateauthority/.
3. **Parameter `APPSTORE_APP_APPLE_ID`.** This is the numeric Apple ID of the app (App Store Connect → App Information). It is not a secret: use `functions/.env.<project>` or answer the deploy prompt. Until it is set, only Sandbox (TestFlight/Xcode) purchases can be verified.
4. **`src/index.ts`:** add a lazy group next to `playBilling`:
   ```ts
   [() => require("./appStoreBilling"), [
     "verifyAppStorePurchase", "appStoreNotifications",
   ]],
   ```
5. **`src/revolut/payments.ts`:**
   - In **`getAvailablePackages`**, add next to `playProductId` (around line 94):
     ```ts
     appStoreProductId: typeof d.appStoreProductId === "string" ? d.appStoreProductId : "",
     ```
   - In **`getMySubscription.subscription`**, add next to `playProductId` (around line 178):
     ```ts
     appStoreProductId: d.appStoreProductId ?? null,
     ```
6. **`src/adminPaymentPackages.ts`:** add the field in three places, mirroring `playProductId`.
   - list mapper (around line 41):
     ```ts
     appStoreProductId: typeof d.appStoreProductId === "string" ? d.appStoreProductId : "",
     ```
   - create (around line 88):
     ```ts
     appStoreProductId: asStr(data.appStoreProductId, "").trim(),
     ```
   - update (around line 134):
     ```ts
     if ("appStoreProductId" in data) update.appStoreProductId = asStr(data.appStoreProductId, "").trim();
     ```
7. **`src/shared/userDataCleanup.ts`** (account deletion): anonymise the new collection like `play_purchases`:
   ```ts
   await step("appStorePurchasesAnonymised", () =>
     anonymiseRecords([db.collection("appstore_purchases").where("uid", "==", uid)], uid));
   ```
8. **`firestore.rules`:** `appstore_purchases` and `appstore_notifications` are server-only. No client rule is needed if the default is deny, so check that it is.
9. **Admin web `PaymentPackagesPanel.tsx`.** The UI text stays **English only**.
   - Add `appStoreProductId: string;` to the type.
   - Add `appStoreProductId: ""` to the empty package.
   - Add a field under "Google Play product ID":
     ```tsx
     <label>
       <span style={{ display: "block", marginBottom: 5, fontSize: "0.82rem", color: "#3C516C" }}>App Store product ID</span>
       <input value={e?.appStoreProductId ?? ""} onChange={(ev) => setE("appStoreProductId", ev.target.value)} placeholder="com.fairco.trap.premium.monthly" />
       <div style={{ fontSize: "0.75rem", color: "#5A6B80", marginTop: 4 }}>
         The iOS app can only sell through In-App Purchase. Create the product in App Store Connect
         (auto-renewable subscription for recurring packages, non-renewing subscription otherwise) and paste its ID here.
         Empty = not sold in the iOS app.
       </div>
     </label>
     ```
10. **App Store Connect** (by the user):
    - create the subscription group and products with the same IDs as above;
    - **App Information → App Store Server Notifications**: set Production and Sandbox URLs, **Version 2**, both pointing to `https://europe-west1-<project>.cloudfunctions.net/appStoreNotifications`;
    - fill in the Paid Apps agreement and tax/banking (required for any IAP).
11. **Test** with a Sandbox tester on TestFlight:
    - buy, then check `users/{uid}.levelId`;
    - in Settings → App Store → Sandbox, cancel and check that a `DID_CHANGE_RENEWAL_STATUS` notification arrives;
    - wait for the accelerated sandbox renewals and expiry.

### Product type mapping

| Package | App Store product type | Expiry used |
|---|---|---|
| `isRecurring: true` | Auto-Renewable Subscription | `expiresDate` from the transaction (renewals via notifications) |
| `isRecurring: false` | Non-Renewing Subscription | `purchaseDate + durationDays(duration)` (same as Play one-time) |

Trials: App Store introductory offers are configured on the product in App Store Connect. The package's `trialDays` is informational on iOS, because Apple decides eligibility.

---

## 2. Version gate for iOS (`getPublicGameSettings`)

The iOS client (`Session.checkAppVersion`) reads `settings.minIosBuild` and `settings.latestIosBuild` (integers, the `CFBundleVersion`). `minIosBuild > build` means a forced update, and `latestIosBuild > build` means a soft prompt.

In `src/adminGameSettings.ts`, add the following everywhere `minAndroidVersionCode` / `latestAndroidVersionCode` appear: defaults, admin update payload, public output (around lines 193, 249 and 310).
```ts
minIosBuild: clampVersionCode(data.minIosBuild, 1),
latestIosBuild: clampVersionCode(data.latestIosBuild, 1),
```
In the admin web Game Settings, add two inputs labelled in English, "Minimum iOS build" and "Latest iOS build", next to the Android ones.

---

## 3. Universal links (invite)

`apple-app-site-association` (no extension, JSON) must be served at
`https://playtrapnow.web.app/.well-known/apple-app-site-association` with `Content-Type: application/json`.

Hosting currently serves `admin-web/dist` with `"ignore": ["**/.*"]`, which would skip `.well-known`.

1. Put the file in `admin-web/public/.well-known/`. Vite copies `public/` into `dist/`.
2. In `firebase.json` → `hosting`:
   ```json
   "ignore": ["firebase.json", "**/node_modules/**"],
   "headers": [{
     "source": "/.well-known/apple-app-site-association",
     "headers": [{ "key": "Content-Type", "value": "application/json" }]
   }]
   ```
   Static files win over the `**` → `/index.html` rewrite, so no rewrite change is needed.
3. Check after the hosting deploy (user's yes):
   ```sh
   curl -sI https://playtrapnow.web.app/.well-known/apple-app-site-association
   ```
   Apple's CDN may take up to 24 hours to pick it up.

The app ID in the file is `5P42US86XL.com.fairco.trap` (Team ID + bundle ID).
