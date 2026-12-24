# iOS ↔ Android parity

This compares the Android app (`android/app/src/main/java/com/fairco/trap`) with the native iOS client (`ios/TrApp`). Status as of 2026-12-05.

Legend: ✅ ported · ⚠️ partly ported (see the note) · ❌ missing on iOS · 🚫 deliberately not on iOS

## 1. Callable functions (Android: 71, iOS: 60 `Fn` cases)

All calls go through `Backend.call(.name, data)` in `Core/Backend.swift`, region `europe-west1`, the same as Android.

### Auth, registration, legal

| Callable | Android | iOS | Status |
|---|---|---|---|
| `bootstrapProfile` | RegisterActivity | RegisterView | ✅ |
| `checkUsernameAvailability` | RegisterActivity, ProfileViewModel | RegisterView, ProfileView | ✅ |
| `claimReferral` | RegisterActivity | RegisterView | ✅ |
| `recordVerificationSent` | LoginActivity, RegisterActivity | AuthService | ✅ |
| `sendEmailVerificationCustom` | LoginActivity, RegisterActivity | AuthService | ✅ |
| `sendPasswordResetCustom` | LoginActivity | AuthService | ✅ |
| `syncMyEmailVerification` | GameActivity | GameViewModel | ✅ |
| `getLegalAcceptanceStatus` | LegalGate | LegalGate | ✅ |
| `acceptLegalDocuments` | LegalGate | LegalGate | ✅ |
| `getLegalDocument` | LegalDocumentActivity | LegalGate | ✅ |
| `getTermsAndConditions` | LegalDocumentActivity | LegalGate | ✅ |
| `getAppTranslations` | TranslationManager | L10n | ✅ |
| `getPublicGameSettings` | SplashActivity, GameViewModel, SubscriptionActivity | Session | ✅ (version gate: see §5) |

### Map, placement, disarm, rewards

| Callable | Android | iOS | Status |
|---|---|---|---|
| `updatePlayerLocation` | GameActivity, LocationTrackingService | GameViewModel | ✅ foreground only (see §4) |
| `trackUserPresence` | GameActivity | GameViewModel | ✅ |
| `triggerFirstLoginTrapGen` | GameActivity | GameViewModel | ✅ |
| `startTrapPlacement` | GameActivity | GameViewModel | ✅ refusal `details.reason = "safe_place_own_base"` → `web_home_err_own_base` (12-07) |
| `tapTrapPlacement` | GameViewModel | GameViewModel | ✅ |
| `cancelTrapPlacement` | GameViewModel | GameViewModel | ✅ |
| `revealNearbyTrap` | TrapDisarmViewModel | DisarmViewModel | ✅ |
| `startTrapDisarm` | GameActivity, TrapDisarmViewModel | DisarmViewModel | ✅ |
| `tapTrapDisarm` | GameViewModel, TrapDisarmViewModel | DisarmViewModel | ✅ |
| `cancelTrapDisarm` | GameViewModel | DisarmViewModel | ✅ |
| `disarmAndCollectTrap` | TrapDisarmViewModel | DisarmViewModel | ✅ |
| `getMyTrapInventory` | GameViewModel | GameViewModel | ✅ also `safePlaceRadiusMeters` + `safePlaceCount` (12-07); 12-21: `activity` (active-day chip / hint in the bag), per item `refillPaused` + `assets` (TrapAssetStore) |
| `listTrapDefinitions` | — | TrapAssetStore | ✅ 12-21: only when a scene of a trap type not in the bag is needed (once per run, silent on error) |
| `setHomeBase` | GameActivity | GameMapView (HomeBasesSheet), GameViewModel | ✅ multi home base (12-07): `{lat, lng, placeId}` moves, `{lat, lng, add: true}` adds; `safe_place_limit` / `_overlap` / `_rate` → localized text |
| `removeHomeBase` | GameActivity | GameMapView (HomeBasesSheet), GameViewModel | ✅ `{placeId}` (12-07) |
| `claimLoginReward` | GameViewModel | GameViewModel | ✅ |
| `claimHourlyDay1Reward` | GameViewModel | — (`Fn` case only) | ❌ first-day hourly reward |
| `getUserInventory` | GameViewModel, AwardsViewModel | — (`Fn` case only) | ❌ cards/items bag |
| `useCard` | GameViewModel | — (`Fn` case only) | ❌ cards |
| `applyRefillAdReward` | GameViewModel | — (`Fn` case only) | 🚫 rewarded ads are not in the iOS build (no AdMob SDK) |

### Profile, ranking, points

| Callable | Android | iOS | Status |
|---|---|---|---|
| `updateProfile` | ProfileViewModel | ProfileView | ⚠️ no photo upload; gender is sent as the localized label, as Android does |
| `setMyUsername` | ProfileViewModel | ProfileView | ✅ |
| `deleteMyAccount` | GameActivity | ProfileView | ✅ (in-app deletion, guideline 5.1.1(v)) |
| `getGlobalLeaderboard` | RankingActivity | RankingView | ⚠️ no category chips |
| `getFriendsLeaderboard` | RankingActivity | RankingView | ✅ |
| `getMyRankSummary` | RankingActivity | RankingView | ⚠️ alliance: summary only |
| `getPointsLeaderboard` | PointsRepository | RankingView | ✅ |
| `getPointsConfig` | PointsRepository | — (`Fn` case only) | ❌ |
| `getMyAchievements` | PointsRepository | — (`Fn` case only) | ❌ achievements screen |
| `getAwardsContent` | AwardsViewModel | — | ❌ awards screen |

### Inbox, support, news

| Callable | Android | iOS | Status |
|---|---|---|---|
| `listMyConversations` | MessagingViewModel | InboxView | ✅ |
| `getConversationThread` | MessagingViewModel, SupportViewModel | InboxView | ✅ |
| `sendDirectMessageToUid` | MessagingViewModel | InboxView | ✅ |
| `getOrCreateConversation` | GameActivity, CaptureHistoryActivity | — (`Fn` case only) | ❌ "message this player" from the map / capture history |
| `listMySupportTickets` | ProfileViewModel, SupportViewModel | InboxView, ProfileView | ✅ |
| `getSupportTicketThread` | SupportViewModel | InboxView | ✅ |
| `createSupportTicket` | GameActivity, ProfileViewModel, SupportViewModel | InboxView, ProfileView | ✅ (no attachments) |
| `replyToSupportTicket` | SupportViewModel | InboxView | ✅ (no attachments) |
| `markNewsOpened` | NewsPush | PushService | ✅ on push tap (before the CTA runs) |

### Friends, invites, capture history

| Callable | Android | iOS | Status |
|---|---|---|---|
| `findUserByIdentifier` | FriendsViewModel | — | ❌ |
| `searchUsersByUsername` | FriendsViewModel | — | ❌ |
| `sendFriendRequest` | FriendsViewModel, GameActivity, CaptureHistoryActivity | — (`Fn` case only) | ❌ |
| `sendFriendRequestByUsername` | FriendsViewModel | — | ❌ |
| `listFriendRequestsDetailed` | FriendsViewModel | — | ❌ |
| `respondToFriendRequest` | FriendsViewModel | — | ❌ |
| `listMyFriendsDetailed` | FriendsViewModel, ConversationsActivity | — | ❌ |
| `removeFriend` | FriendsViewModel | — | ❌ |
| `generateInviteLink` | InviteViewModel | — (`Fn` case only) | ❌ invite screen (incoming links work: see BUILD.md §7) |
| `listMyCaptures` | CaptureHistoryActivity | — | ❌ |
| `listPlayersWhoCapturedMe` | CaptureHistoryActivity | — | ❌ |

The friends leaderboard works because the server builds it. Managing friends on iOS is the largest missing block.

### Promos

| Callable | Android | iOS | Status |
|---|---|---|---|
| `getActivePromos` | PromoManager | PromoManager | ✅ on start, on resume after 5 min, hourly |
| `logPromoEvent` | PromoManager | PromoManager | ✅ impression **before** showing (`allowed:false` → not shown), then click / dismiss with `channel` |

Promo triggers, window (server `timeZone`, ISO weekdays, wrapping hours), caps, the box-only global cooldown and the "never over a minigame / placement" rule follow Android `PromoManager`. The notification channel is a local notification (`type:"promo"`); `newsPushOptOut` blocks only that channel.

### Coupons

| Callable | Android | iOS | Status |
|---|---|---|---|
| `validateCoupon` | SubscriptionActivity | SubscriptionView | ✅ `platform:"ios"`; uses `store.iosOfferId` and, when present, `store.iosSignature` (no second call); `detail: ios_offer_signing_not_configured` → `ios_coupon_offer_unavailable`; `resource-exhausted` → `error_too_many_attempts`. A code from a push / promo CTA or a link is validated automatically; without a package (e.g. `?coupon=XMAS50`) annual packages are tried first and `wrong_package` moves on to the next one. Reasons: `gift_code_web_only` → `ios_coupon_not_in_app` (neutral, no website), `no_store_offer` → `ios_coupon_offer_unavailable` (Android's `coupon_err_no_store_offer` mentions the website: not allowed on iOS), `rate_limited` → `error_too_many_attempts`, `price_too_low` / `coupon_offer_without_coupon` / unknown → `coupon_err_generic`. |
| `getIosPromotionalOfferSignature` | — | StoreService | ✅ only when `validateCoupon` gave no signature; keyId/nonce/timestamp/signature form (the `jws` option needs iOS 18.4+, the app targets 17); `ios_offer_signing_not_configured` → `ios_coupon_offer_unavailable`, other reservation errors → `coupon_err_generic` |
| `releaseCouponReservation` | SubscriptionActivity | StoreService, SubscriptionView | ✅ on cancel / failed purchase, "Remove coupon", leaving the screen |
| `verifyAppStorePurchase` + `reservationId` | — | StoreService | ✅ client, final §6 contract: sends JWS + `transactionId` + `packageId?` + `reservationId?` (+ `offerId`); `appAccountToken` on every purchase; reads `{ok, levelId, membershipExpiresAt (ms), couponApplied, alreadyProcessed?}` – active = `ok` and `membershipExpiresAt` in the future (`alreadyProcessed` counts as success). Errors (§6.4): `app_account_token_mismatch` / another account → `ios_purchase_other_account`; `invalid_transaction` / `wrong_bundle` → `ios_purchase_invalid`; `transaction_revoked` / `transaction_expired` → own texts – these are **finished** (no endless re-delivery; Restore still sees them). `unavailable`, `not-found`, `app_store_api_not_configured`, `product_mismatch`, `unknown_product`, network → `ios_purchase_verify_later`, transaction **kept** (StoreKit re-delivers it). Restore shows the first refusal instead of "No purchases". · ⚠️ backend `appStore.ts` exported locally, not deployed. |

Code sources: the "Coupon code" field, `trapp://subscription?code=` / `?coupon=`, `https://playtrapp.com/?code=` (universal link, AASA in `ios/backend-draft/playtrapp.com/`), and the `discountCode` of a news push or promo CTA. App Store offer codes are redeemed through Apple's own sheet ("Redeem App Store offer code").

### Subscriptions and payments

| Callable | Android | iOS | Status |
|---|---|---|---|
| `getAvailablePackages` | SubscriptionActivity | SubscriptionView | ✅ shows packages that have an `appStoreProductId` |
| `getMySubscription` | SubscriptionActivity | SubscriptionView | ✅ |
| `verifyPlayPurchase` | SubscriptionActivity | — | 🚫 iOS uses `verifyAppStorePurchase` |
| `verifyAppStorePurchase` | — | StoreService | ✅ client (see Coupons) · ⚠️ backend `appStore.ts` exported locally, not deployed |
| `cancelMySubscription` | SubscriptionActivity | — | 🚫 Apple subscriptions are cancelled in the App Store. iOS opens Apple's `manageSubscriptionsSheet` ("Manage subscription" button). |
| `createCheckoutSession` (Stripe) | SubscriptionActivity | — | 🚫 guideline 3.1.1: digital goods only through IAP |
| `createRevolutCheckout` | SubscriptionActivity | — | 🚫 same |
| `createDonation` | DonationActivity | — | 🚫 same (donations in a game need IAP or are not allowed) |

Annual plan: Monthly ↔ Yearly toggle when both kinds can be bought (`duration` `1y`/`12m`); "≈ N months free" = 12 − yearly ÷ monthly App Store price of the same `levelId`, shown only for 2–11.

### Growth (AJANDEKKOD-KARACSONY-FUNKCIOK-2026-12-05 §3–4)

| Callable / setting | Android | iOS | Status |
|---|---|---|---|
| `getNearbyTraps({lat,lng,radiusM:1000})` → `{ok, traps, radiusM, serverTime}` | — (not yet) | GameViewModel | ✅ client (`isMine` per trap) · ⚠️ exported locally, not deployed. Start, every 20 s while the map is visible and in the foreground, after > 100 m; stops in the background. `not-found` / `unimplemented` → the old `traps` status listener comes back (fallback). |
| `getMyOnboarding` → `{ok, enabled, showIntro, practicePlacementSeconds, practiceDisarmSeconds}`, `saveMyOnboarding({status:"done"\|"skipped"})` | OnboardingIntro.kt | OnboardingModel.swift | ✅ client (not compiled) · ⚠️ not deployed. Called only when `settings.onboarding.enabled`; again from Profile → "onb_replay" (nothing is saved then). |
| `getDailyQuests` → `{ok, enabled, dailyQuests}`, `swapDailyQuest({questId})`, `claimDailyQuestBonus({day})`; extra `dailyQuests` field in the answers of `updatePlayerLocation`, `tapTrapPlacement`, `revealNearbyTrap`, `tapTrapDisarm` | DailyQuests.kt | DailyQuests.swift | ✅ client (not compiled) · ⚠️ not deployed. Called only when `settings.dailyQuests.enabled`; off → no chip. Award screens of quest points: Android only (iOS has none for the other points either). |
| `getMyRevenges` → `{ok, enabled, gentle, revenges, done}`; extra `revenge` field in the answer of `updatePlayerLocation`; `revenge*` keys in the `trap_captured_you` / `trap_captured` pushes | Revenges.kt | Revenges.swift | ✅ client (not compiled) · ⚠️ not deployed. Called only when `settings.revenge.enabled`; off → nothing visible. Badge once per revenge id: on the victory sheet, or as a toast from `done`. `startsAtMs` / push `revengeStartsAtMs` (12-23): only while a capture stop runs, shows "the time starts after your stop". |
| `getMyTrapInventory({decoy: true})` → extra `decoy` map; `startTrapPlacement({…, decoy: true})`; `decoy` in the last `tapTrapDisarm` answer; `decoy` on own traps (`traps` listener, `getNearbyTraps`); `decoy` / `points` keys in the `trap_disarmed` push | Decoys.kt | Decoys.swift | ✅ client (not compiled) · ⚠️ not deployed. Server switch `game_settings/global.decoy.enabled`; off → nothing visible. |
| `placementBlockedUntilEpochMs` in `getMyTrapInventory`, the capture answer of `updatePlayerLocation` and the `trap_captured_you` push; `startTrapPlacement` refusal `details = {reason: "capture_stop", untilEpochMs}` | CaptureStop.kt | CaptureStop.swift | ✅ client (not compiled) · ⚠️ not deployed. Server switch `game_settings/global.captureStop.enabled`; off → nothing visible (12-23). |
| `getMySeason` → `{ok, enabled, season, previous, previousPending, badges, weekly}`; `getFriendsLeaderboard({period})`; `season_result` push → ranking | Seasons.kt, RankingActivity, ProfileCompose | Seasons.swift, RankingView, ProfileView | ✅ client (not compiled) · ⚠️ not deployed. Server switch `game_settings/global.seasons.enabled`; off → the screens are as before. |
| `getShareInfo` → `{ok, enabled, events, baseUrl, code, name}`, `recordShare({kind})` | Share.kt | Sharing.swift | ✅ client (not compiled) · ⚠️ not deployed. Server switch `game_settings/global.sharing.enabled`; off → no share buttons. Buttons: victory sheet, season panel, season badges, weekly rank, Profile → invite. Android also has it on the badge award screen (iOS has no such screen) and reads the friend's code from the Play install referrer; the App Store hands over nothing, so on iPhone the code is typed in by hand. |
| `getMyReferral` → `{code, referredBy, invitedCount, rewardedCount, shareUrl, enabled, inviteeDiscountPercent, rewardMonths}` | — | ReferralSection (Profile) | ✅ client · ⚠️ exported locally, not deployed. `enabled:false` / `settings.referralEnabled:false` / error / empty code → card hidden; `referredBy` set → no friend-code field; hint shows `inviteeDiscountPercent` + `rewardMonths`. |
| `applyReferralCode({code, deviceId})` | — | ReferralSection | ✅ client · ⚠️ not deployed. Code is **case-sensitive** (trim only, no uppercasing, `_`/`-` allowed, ≤ 32), `deviceId` = `identifierForVendor`. Success → coupon code (copy) + `discountPercent` + `validUntil` + "Buy with coupon". Reasons: `invalid_code`, `self`, `already_applied`, `device_used`/`email_used`, `window_over`, `paid_already`, `disabled`, `coupon_issue_failed` (field stays for that code so a retry after ~2 min collects the coupon). An invite link (`/invite?ref=`) pre-fills the field. |
| `settings.ratingPrompt` / `settings.referralEnabled` (getPublicGameSettings) | — | RatingPrompt / ReferralModel | ✅ client · ⚠️ backend local, not deployed; `ratingPrompt` missing → off (defaults 3 days / 5 wins / 90 days) |
| `setWeeklyDigestOptOut({optOut})` | — | Profile → News toggle | ✅ client · ⚠️ not deployed; `not-found`/`unimplemented` → direct write of `users.weeklyDigestOptOut` (rule allowed locally) |
| `setNewsletterOptIn({optIn})` | — | Profile → News "Offers by e-mail" | ✅ client · ⚠️ not deployed. Only for accounts with an e-mail; state from `users.newsletterOptIn`; `failed-precondition` → "Verify your e-mail address first". |
| pushes `weekly_digest`, `news` + `subtype` `win_back` / `abandoned_checkout` | — | PushService | ✅ client: `weekly_digest` → map. `news` without `broadcastId` works (`markNewsOpened` only when present); `win_back` → subscription with `discountCode`; `abandoned_checkout` → `deepLink` (`trapp://subscription[?package=]`), else `packageId`, no coupon. |
| promo `variantId` (A/B) | — | PromoManager | ✅ parsed from `getActivePromos`, sent with every `logPromoEvent` (impression, click, dismiss; local promo notification carries it) |

`Fn` cases declared but never called on iOS: `applyRefillAdReward`, `claimHourlyDay1Reward`, `generateInviteLink`, `getMyAchievements`, `getOrCreateConversation`, `getPointsConfig`, `getUserInventory`, `sendFriendRequest`, `useCard`. They are kept so the missing screens can be added without touching `Backend.swift`.

## 2. Firestore listeners (Android: 6 types)

| Listener | Android | iOS | Status |
|---|---|---|---|
| `users/{uid}` (game state, level, home base, membership) | GameViewModel | GameViewModel | ✅ |
| `traps` where `status` (nearby, filtered by distance on the client) | GameViewModel | GameViewModel | ↪️ replaced by `getNearbyTraps`; only a fallback while the callable is not deployed |
| `traps` where `ownerUid == uid` (my traps) | GameViewModel | GameViewModel | ✅ |
| `conversations` where `participants` array-contains `uid` | InboxBadgeViewModel | InboxBadgeModel | ✅ |
| `support_tickets` where `uid` + `hasUnreadUser` | InboxBadgeViewModel | InboxBadgeModel | ✅ |
| `users/{uid}/inbox_news` (newest first, limit 100) | InboxBadgeViewModel, NewsActivity | InboxBadgeModel (badge and list from one listener) | ✅ |

## 3. Screens and flows

| Flow | iOS | Status |
|---|---|---|
| E-mail sign-in, registration, verification e-mail, password reset | LoginView, RegisterView, AuthService | ✅ |
| Google sign-in | AuthService (GoogleSignIn 8) | ✅ needs `GoogleService-Info.plist` (BUILD.md §3) |
| Sign in with Apple | AuthService | ✅ new on iOS (guideline 4.8), uses the Firebase Apple provider |
| Legal re-acceptance gate | LegalGateView | ✅ same `getLegalAcceptanceStatus` / `acceptLegalDocuments` flow |
| Map, trap placement, disarm (tap game), compass to the nearest trap | GameMapView (MapKit), DisarmViewModel | ✅ |
| Trapped / victory overlays, sounds | GameMapView, SoundPlayer | ✅ `sfx_*.wav`, effect-kind fallback, "Sound_Enabled" switch on Profile |
| Home bases (multi, 12-07) | GameMapView (`HomeBasesSheet`), GameViewModel, Models (`HomeBase.list`) | ✅ every base's circle with the level radius (`safePlaceRadiusMeters`); bases above `safePlaceCount` are paused: dashed, faint purple circle + "paused" row. House button → list: distance, "Move here", delete with confirmation, "+ New base where you are now" while the plan has room, upsell → SubscriptionView for free players. Reads `users.homeBases`, falls back to the legacy `homeBase` (id `"home"`). Texts: the webapp's `web_home_*` + `web_legend_home_paused` keys (all 42 languages, source `ios/tools/homebases_extra_strings.py`). Same UI as the webapp `HomeBasesModal`; Android: being ported in parallel (GameActivity `HomeBasesSheet`). |
| Daily login reward | GameViewModel | ✅ |
| Inbox: messages, support tickets, news | InboxView, NewsView | ✅ (support without attachments) |
| News push (`data.type="news"`) | PushService, DeepLinks, TrAppNotificationService | ✅ picture via the Notification Service Extension; tap → `subscription` CTA opens the subscription sheet with the package preselected and `discountCode` prefilled, `url` → Safari, otherwise the news item. `fcmLocale` is stored next to the token. |
| News list on iPad | InboxView (`NavigationSplitView` in regular width) | ✅ list + detail side by side |
| Push: `trap_captured_you`, `trap_captured` | PushService | ✅ queued and shown on the map, same as Android |
| Push: `trap_nearby` | system notification, PushService | ✅ data comes localized from the server; banner in the foreground; a tap opens the map tab |
| In-game promo box + promo notification | PromoManager, PromoBoxView, GameMapView | ✅ |
| Coupon code on the subscription screen | SubscriptionView, StoreService | ✅ client; needs promotional offers in App Store Connect + IAP key on the server (BUILD.md §11) |
| iPad | all screens | ✅ `TARGETED_DEVICE_FAMILY 1,2`, all orientations on iPad (iPhone stays portrait), list pages max. 720 pt wide |
| Profile: name, username, language, legal documents, support, sign out | ProfileView | ✅ |
| Account deletion | ProfileView | ✅ Note: this does **not** cancel an Apple subscription. The confirmation dialog says so (`ios_delete_sub_hint`, all 42 languages). |
| Ranking (global, friends, points) | RankingView | ⚠️ see §1 |
| Subscription | SubscriptionView, StoreService (StoreKit 2) | ✅ client; backend draft; coupon code + App Store offer-code sheet |
| App version gate (force/soft update) | Session, RootView | ✅ client; needs `minIosBuild` / `latestIosBuild` on the server (backend-draft README §2) |
| Maintenance screen | — | ❌ Android has `MaintenanceActivity`, but nothing starts it (dead code), so nothing to port |
| Intro / landing carousel | — | ❌ iOS starts on the sign-in screen |
| Friends, invite, capture history, awards, achievements, donation | — | ❌ / 🚫 see §1 |
| Ads (AdMob) and refill | — | 🚫 not in the iOS build |
| Light/dark theme switch | — | ⚠️ iOS is dark only (`UIUserInterfaceStyle = Dark`) |
| Translations | 42 `.lproj` from Android `res/values-*` + `ios_*` keys | ✅ all TrApp languages, 0 missing keys. Server overrides are applied through `getAppTranslations`. |

## 4. Behaviour differences on purpose

- **Location: "When In Use" only** (`NSLocationWhenInUseUsageDescription`; "Always" is never requested). Position updates stop when the app goes to the background, except while the player's own placing / disarming countdown runs and `game_settings/global.backgroundPlacement.enabled` is on (2026-12-22, `UIBackgroundModes: location`, blue indicator, local notification at the end). Android does the same with `HoldForegroundService`, which also has a running notification with the time left and "Stop"; iOS has only the system indicator. Being caught while closed still works, because the server checks the last stored position and sends `trap_captured_you`.
- **Payments: In-App Purchase only.** A Google Play or Stripe/Revolut subscription bought on Android stays valid on iOS (the server sets `levelId`), but it cannot be managed from the iPhone. The current-plan card shows it, but not where it was bought (the `gateway` field is read but not displayed — a small follow-up).
- **Sign in with Apple** is offered next to Google, as guideline 4.8 requires.
- **App Check** uses App Attest (`AppCheckDebugProviderFactory` in Debug builds; see BUILD.md §5).

## 5. Open items that need the user or the backend

1. Backend: apply `ios/backend-draft/` (App Store billing, `appStoreProductId`, `minIosBuild` / `latestIosBuild`, AASA hosting). It is **not deployed**, and it has not been type-checked because `@apple/app-store-server-library` is not installed. Run `npm run build` after applying it.
2. App Store Connect (by the user): IAP products, server notification URL, Paid Apps agreement, and one **promotional offer per coupon discount tier** on each subscription (ids into the coupon store-offer settings); an **In-App Purchase key** for the server-side offer signature (BUILD.md §11).
3. playtrapp.com: host `ios/backend-draft/playtrapp.com/.well-known/apple-app-site-association` (coupon universal links), on the user's yes.
4. `AppInfo.appStoreURL` has a placeholder ID (`id0000000000`). Set it once the App Store record exists.
5. `LoginView`: replace the generic "G" with the official Google mark (Google branding guidelines).
6. The Swift code has not been compiled yet (no Mac in this environment). A static review found and fixed two compile errors (`LegalGate` payload type, `AuthErrors.domain`). The first build on a Mac or in Xcode Cloud may still need small fixes.
