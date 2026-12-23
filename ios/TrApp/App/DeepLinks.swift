import Foundation
import UIKit

/// One place for every "open X" request coming from outside the current screen:
/// news / trap_nearby pushes, promo boxes and promo notifications, and URLs
/// (`trapp://subscription?code=CODE` or `?coupon=CODE` – win-back / XMAS50 pushes –,
/// `https://playtrapp.com/?code=CODE`).
/// MainTabView observes it: `newsId` → Inbox › News item, `subscription` → subscription sheet
/// with the package preselected and the coupon code prefilled, `mapRequest` → Map tab.
/// Same targets as Android NewsRouter / PromoRouter (docs/PUSH-TABLET-ORA-ARAK-2026-12-05.md §2,
/// docs/KUPONOK-ES-HIRLEVEL-2026-12-05.md §1).
@MainActor
final class DeepLinks: ObservableObject {
    static let shared = DeepLinks()

    struct SubscriptionLink: Identifiable, Equatable {
        let id = UUID()
        let packageId: String?
        let code: String?
    }

    /// News item to open in Inbox › News (InboxView clears it once shown).
    @Published var newsId: String?
    /// Subscription screen to present (MainTabView shows it as a sheet and clears it).
    @Published var subscription: SubscriptionLink?
    /// Incremented when the map should come to the front (trap_nearby tap).
    @Published private(set) var mapRequest = 0
    /// True until MainTabView has opened the ranking (season_result tap, also on a cold start).
    @Published var rankingRequest = false

    // CTA types (backend newsBroadcasts.ts / promos.ts).
    nonisolated static let ctaNone = "none"
    nonisolated static let ctaOpenApp = "open_app"
    nonisolated static let ctaSubscription = "subscription"
    nonisolated static let ctaURL = "url"

    func openMap() { mapRequest &+= 1 }
    /// PT7: season_result push → Ranking tab.
    func openRanking() { rankingRequest = true }

    func openSubscription(packageId: String?, code: String?) {
        subscription = SubscriptionLink(packageId: Self.clean(packageId), code: Self.cleanCode(code))
    }

    /// Runs a CTA. Returns false when there was nothing to open (none / open_app / bad url),
    /// so the caller can fall back (a news push then opens the news item).
    @discardableResult
    func openCta(type: String?, packageId: String?, code: String?, url: String?) -> Bool {
        switch type ?? Self.ctaNone {
        case Self.ctaSubscription:
            openSubscription(packageId: packageId, code: code)
            return true
        case Self.ctaURL:
            guard let u = Self.webURL(url) else { return false }
            UIApplication.shared.open(u)
            return true
        default:
            return false
        }
    }

    /// Handles app URLs. Returns true when the URL was ours.
    @discardableResult
    func handle(url: URL) -> Bool {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let q = { (name: String) in comps?.queryItems?.first { $0.name == name }?.value }
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        if scheme == AppInfo.urlScheme {
            switch host {
            case "subscription":
                openSubscription(packageId: q("packageId") ?? q("package"), code: q("code") ?? q("coupon"))
                return true
            case "news":
                let id = url.pathComponents.dropFirst().first ?? q("id")
                guard let id = Self.clean(id) else { return false }
                newsId = id
                return true
            case "map":
                openMap()
                return true
            default:
                return false
            }
        }
        // https://playtrapp.com/?code=CODE (universal link; AASA hosted on playtrapp.com).
        if scheme == "https", AppInfo.couponHosts.contains(host), let code = Self.cleanCode(q("code") ?? q("coupon")) {
            openSubscription(packageId: q("packageId") ?? q("package"), code: code)
            return true
        }
        return false
    }

    nonisolated static func webURL(_ s: String?) -> URL? {
        guard let s = clean(s), let u = URL(string: s), let sc = u.scheme?.lowercased(),
              sc == "https" || sc == "http" else { return nil }
        return u
    }

    nonisolated static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// Coupon codes: trimmed, upper-cased, max. 32 characters (coupon ids are `[A-Z0-9-]{4,32}`).
    nonisolated static func cleanCode(_ s: String?) -> String? {
        guard let t = clean(s) else { return nil }
        return String(t.uppercased().prefix(32))
    }
}
