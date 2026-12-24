import Foundation
import UIKit
import UserNotifications
import FirebaseAuth
import FirebaseFirestore
import FirebaseMessaging

/// FCM on iOS (APNs → FCM). Port of Android TrapMessagingService:
/// - token stored at users/{uid}.fcmToken (same field the backend already reads);
/// - "trap_captured_you" / "trap_captured" payloads are queued so the map shows the
///   trapped / victory overlay when the player opens the app (first writer wins);
/// - "news" (admin broadcast): tap → CTA (subscription / url) or the news item, + markNewsOpened;
/// - "trap_nearby" (title/body localised by the server): tap → map;
/// - "trap_disarmed" (12-21: with `trapTypeId`): queued, the map shows the `disarmed_owner` scene;
/// - "promo" (local notification from PromoManager): tap → logPromoEvent click + CTA.
/// - users/{uid}.fcmLocale = app language, so server-side texts come in the player's language.
/// Requires the APNs auth key uploaded to Firebase (see BUILD.md).
@MainActor
final class PushService: NSObject, ObservableObject {
    static let shared = PushService()

    static let pendingTrappedKey = "pending_trapped_event"
    static let pendingVictoryKey = "pending_capture_victory_event"
    /// "trap_disarmed" (12-21, payload has `trapTypeId`): the owner's `disarmed_owner` trap scene.
    static let pendingDisarmedKey = "pending_trap_disarmed_event"
    /// Posted (any thread) after a push queued an event, so the open map can show it at once.
    nonisolated static let eventQueuedNotification = Notification.Name("TrAppPushEventQueued")

    func configure() {
        Messaging.messaging().delegate = self
        UNUserNotificationCenter.current().delegate = self
        registerCategories()
    }

    /// M4 (VEDELEM-ATNEZES-2026-12-06): capture pushes ("trap_captured" / "trap_captured_you") use
    /// this category, so with "Show previews: When unlocked / Never" the lock screen shows only a
    /// neutral placeholder instead of who caught whom. The category comes from the APNs payload
    /// (`aps.category`) or is set by the Notification Service Extension (same identifier).
    static let trapCategory = "trap_event"

    func registerCategories() {
        let trap = UNNotificationCategory(identifier: Self.trapCategory, actions: [], intentIdentifiers: [],
                                          hiddenPreviewsBodyPlaceholder: T("notif_public_event"),
                                          options: [])
        UNUserNotificationCenter.current().setNotificationCategories([trap])
    }

    /// Asks for notification permission (once) and registers with APNs.
    func requestAuthorization() {
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    /// Called after sign-in: makes sure the current token is on the user document.
    func syncToken() {
        requestAuthorization()
        Messaging.messaging().token { token, _ in
            guard let token else { return }
            Task { @MainActor in self.store(token) }
        }
    }

    private func store(_ token: String) {
        guard let uid = Auth.auth().currentUser?.uid else { return }
        // fcmLocale (≤ 16 chars, rules-checked): language of server-built pushes (news, trap_nearby).
        Firestore.firestore().collection("users").document(uid)
            .updateData(["fcmToken": token, "fcmLocale": L10n.shared.apiLang]) { _ in
                // non-fatal; retried on the next token refresh
            }
    }

    /// Called after an in-app language change (Android LocaleManager → fcmLocale).
    func syncLocale() {
        registerCategories()   // placeholder text in the new language
        guard let uid = Auth.auth().currentUser?.uid else { return }
        Firestore.firestore().collection("users").document(uid)
            .updateData(["fcmLocale": L10n.shared.apiLang]) { _ in }
    }

    /// Removes this device's token from the profile on sign-out (only if it is still ours,
    /// so an Android device of the same player keeps receiving pushes).
    func clearTokenOnSignOut() {
        guard let uid = Auth.auth().currentUser?.uid, let mine = Messaging.messaging().fcmToken else { return }
        let ref = Firestore.firestore().collection("users").document(uid)
        ref.getDocument { snap, _ in
            guard (snap?.data()?["fcmToken"] as? String) == mine else { return }
            ref.updateData(["fcmToken": FieldValue.delete()])
        }
    }

    // MARK: Local notification (PT3)

    private static let holdEndId = "hold_end"

    /// The placing / disarming countdown ended while the phone was locked or another app was open.
    func notifyHoldEnd(titleKey: String) {
        let content = UNMutableNotificationContent()
        content.title = T(titleKey)
        content.body = T("hold_open")
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Self.holdEndId, content: content, trigger: nil))
    }

    func clearHoldEnd() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.holdEndId])
    }

    // MARK: Payload handling

    nonisolated static func handle(userInfo: [AnyHashable: Any]) {
        let d = userInfo.reduce(into: [String: String]()) { acc, kv in
            if let k = kv.key as? String { acc[k] = "\(kv.value)" }
        }
        let defaults = UserDefaults.standard
        switch d["type"] ?? "" {
        case "trap_captured_you":
            guard defaults.string(forKey: pendingTrappedKey) == nil else { return }
            var event: [String: Any] = [
                "trapTypeId": d["trapTypeId"] ?? "", "iconKey": d["iconKey"] ?? "", "soundKey": d["soundKey"] ?? "",
                "emoji": d["emoji"] ?? "", "imageUrl": d["imageUrl"] ?? "", "effectKind": d["effectKind"] ?? "warning",
                "effectValue": Double(d["effectValue"] ?? "") ?? 0, "ownerUid": d["ownerUid"] ?? "",
                "ownerUsername": d["ownerUsername"] ?? "",
                "trapId": d["trapId"] ?? "", "captureId": d["captureId"] ?? "",
            ]
            // PT5: same shape as the `revenge` field of updatePlayerLocation.
            if let end = Int64(d["revengeExpiresAtMs"] ?? "") {
                var revenge: [String: Any] = ["expiresAtMs": end, "gentle": d["revengeGentle"] == "true"]
                if let start = Int64(d["revengeStartsAtMs"] ?? "") { revenge["startsAtMs"] = start }
                event["revenge"] = revenge
            }
            if let end = Int64(d["placementBlockedUntilEpochMs"] ?? "") { event["placementBlockedUntilEpochMs"] = end }
            save(event, key: pendingTrappedKey)
        case "trap_captured":
            guard defaults.string(forKey: pendingVictoryKey) == nil else { return }
            let event: [String: Any] = [
                "trapTypeId": d["trapTypeId"] ?? "", "iconKey": d["iconKey"] ?? "", "soundKey": d["soundKey"] ?? "",
                "emoji": d["emoji"] ?? "", "imageUrl": d["imageUrl"] ?? "", "effectKind": d["effectKind"] ?? "warning",
                "capturedUsername": d["capturedUsername"] ?? "",
                // PT5: "Revenge! Double points" badge
                "revengeMultiplier": Int(d["revengeMultiplier"] ?? "") ?? 0, "revengeGentle": d["revengeGentle"] == "true",
            ]
            RevengesModel.markSeen(d["revengeId"] ?? "")
            save(event, key: pendingVictoryKey)
        case "trap_disarmed":
            // Latest one wins; GameViewModel shows the scene only when the trap type has a picture.
            let event: [String: Any] = [
                "trapTypeId": d["trapTypeId"] ?? "", "trapId": d["trapId"] ?? "",
                "decoy": d["decoy"] == "true", "points": Int(d["points"] ?? "") ?? 0,   // PT6: my decoy worked
            ]
            save(event, key: pendingDisarmedKey)
            NotificationCenter.default.post(name: eventQueuedNotification, object: nil)
        default: break
        }
    }

    nonisolated private static func save(_ event: [String: Any], key: String) {
        if let data = try? JSONSerialization.data(withJSONObject: event), let s = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(s, forKey: key)
        }
    }

    /// Reads and clears a queued event.
    static func takePending(_ key: String) -> [String: Any]? {
        guard let s = UserDefaults.standard.string(forKey: key) else { return nil }
        UserDefaults.standard.removeObject(forKey: key)
        return (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }
}

extension PushService: MessagingDelegate {
    nonisolated func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard let fcmToken else { return }
        Task { @MainActor in PushService.shared.store(fcmToken) }
    }
}

extension PushService: UNUserNotificationCenterDelegate {
    /// Foreground: queue the event and still show the banner (the map listeners also react).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        PushService.handle(userInfo: notification.request.content.userInfo)
        return [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        PushService.handle(userInfo: info)
        let str = { (k: String) -> String? in
            guard let v = info[k] else { return nil }
            let s = "\(v)".trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : s
        }
        let type = str("type") ?? ""
        await MainActor.run {
            let links = DeepLinks.shared
            switch type {
            case "news":
                // Admin news (Android NewsRouter): count the open, then subscription / Safari / item.
                // Personal offers come as news too (§7), with a `subtype` and not always a broadcastId:
                //  - win_back: { category:"offer", ctaType:"subscription", discountCode, ctaLabel }
                //  - abandoned_checkout: { ctaType:"subscription", packageId, deepLink:"trapp://subscription[?package=…]",
                //    discountCode:"" } – no coupon.
                // Both open the subscription screen (with the coupon when there is one).
                let id = str("broadcastId")
                if let id { Backend.fire(.markNewsOpened, ["broadcastId": id]) }
                switch str("subtype") ?? "" {
                case "win_back", "abandoned_checkout":
                    if let s = str("deepLink"), let u = URL(string: s), links.handle(url: u) { break }
                    links.openSubscription(packageId: str("packageId"), code: str("discountCode") ?? str("coupon"))
                default:
                    if links.openCta(type: str("ctaType"), packageId: str("packageId"),
                                     code: str("discountCode") ?? str("coupon"), url: str("url")) { break }
                    if let id { links.newsId = id }
                }
            case "trap_nearby":
                links.openMap()
            case PromoManager.notificationType:
                PromoManager.shared.notificationTapped(info)
            case "weekly_digest":
                // Weekly summary (weeklyDigest.ts: weekKey, newTraps, disarms) → map.
                links.openMap()
            case "season_result":
                // PT7: the month / week is over (seasons.ts) → ranking.
                links.openRanking()
            default:
                // Any other push that carries an app link (e.g. a campaign).
                if let s = str("deepLink") ?? str("link"), let u = URL(string: s) { links.handle(url: u) }
            }
        }
    }
}
