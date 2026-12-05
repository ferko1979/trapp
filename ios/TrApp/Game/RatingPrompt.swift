import Foundation
import StoreKit
import UIKit

/// Store rating prompt (AJANDEKKOD-KARACSONY-FUNKCIOK-2026-12-05 §4 "Értékelés kérése"):
/// after a successful capture / disarm, at most every `cooldownDays` (90), not before day `minDays` (3)
/// and only after the `minWins`-th (5th) win. Server switch: `ratingPrompt {enabled, minDays, minWins,
/// cooldownDays}` from getPublicGameSettings → settings (general_settings/global.ratingPrompt).
/// No settings from the server → disabled. Apple itself also caps the sheet (3× / 365 days) and
/// may show nothing; the app never asks "do you like it?" first (guideline 5.6.1).
@MainActor
final class RatingPrompt {
    static let shared = RatingPrompt()

    struct Config: Equatable {
        var enabled = false
        var minDays = 3
        var minWins = 5
        var cooldownDays = 90
    }

    private(set) var config = Config()
    private let defaults = UserDefaults.standard
    private let firstSeenKey = "rating_prompt_first_seen"
    private let winsKey = "rating_prompt_wins"
    private let lastKey = "rating_prompt_last"
    private var asking = false

    private init() {
        if defaults.object(forKey: firstSeenKey) == nil {
            defaults.set(Date().timeIntervalSince1970, forKey: firstSeenKey)
        }
    }

    /// Session.checkAppVersion passes `settings.ratingPrompt` (nil → off).
    func configure(_ m: [String: Any]?) {
        guard let m else { config = Config(); return }
        config = Config(enabled: m.bool("enabled"),
                        minDays: max(0, m.int("minDays") ?? 3),
                        minWins: max(1, m.int("minWins") ?? 5),
                        cooldownDays: max(1, m.int("cooldownDays") ?? 90))
    }

    /// A successful capture or disarm.
    func recordWin() {
        defaults.set(defaults.integer(forKey: winsKey) + 1, forKey: winsKey)
    }

    private var eligible: Bool {
        guard config.enabled else { return false }
        let now = Date().timeIntervalSince1970
        let day: Double = 86_400
        let firstSeen = defaults.double(forKey: firstSeenKey)
        guard firstSeen > 0, now - firstSeen >= Double(config.minDays) * day else { return false }
        guard defaults.integer(forKey: winsKey) >= config.minWins else { return false }
        let last = defaults.double(forKey: lastKey)
        return last == 0 || now - last >= Double(config.cooldownDays) * day
    }

    /// Called once the reward / victory card is closed: waits a moment so the sheet never covers it.
    func maybeAsk() {
        guard eligible, !asking else { return }
        asking = true
        Task { @MainActor in
            defer { asking = false }
            try? await Task.sleep(for: .seconds(1))
            guard eligible,
                  let scene = UIApplication.shared.connectedScenes
                    .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene else { return }
            defaults.set(Date().timeIntervalSince1970, forKey: lastKey)
            AppStore.requestReview(in: scene)
        }
    }
}
