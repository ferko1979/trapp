import Foundation
import UIKit

enum AppInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    static var build: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0 }

    /// Players must be at least this old (same as Android RegisterActivity.MINIMUM_AGE).
    static let minimumAge = 18

    /// Invite / universal links (Android: https://playtrapnow.web.app/invite?ref=XXXX).
    static let inviteHost = "playtrapnow.web.app"
    static let invitePath = "/invite"
    /// Custom URL scheme (Info.plist CFBundleURLTypes): trapp://subscription?code=CODE
    static let urlScheme = "trapp"
    /// Universal-link hosts whose `?code=` opens the subscription screen with the coupon prefilled.
    static let couponHosts: Set<String> = ["playtrapp.com", "www.playtrapp.com"]

    /// App Store page, opened by the update prompt.
    static let appStoreURL = URL(string: "https://apps.apple.com/app/id0000000000")!  // TODO: real App Store ID after ASC app record exists

    /// Topmost view controller — needed by Google Sign-In and Apple re-auth.
    @MainActor
    static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        var vc = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }
}
