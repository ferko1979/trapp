import Foundation
import FirebaseAuth
import FirebaseFirestore

/// App-level navigation state (Android SplashActivity.navigate + LandingActivity).
@MainActor
final class Session: ObservableObject {
    static let shared = Session()

    enum Route: Equatable {
        case splash
        case forceUpdate
        case signedOut
        case needsProfile      // Apple / Google account without a TrApp profile yet
        case needsAge          // existing account without a birth date: one-time confirmAge (K1/M2)
        case ready
    }

    @Published var route: Route = .splash
    @Published var softUpdateAvailable = false
    @Published private(set) var uid: String?
    /// Referral code from an invite universal link (claimed after registration).
    @Published var pendingReferral: String?
    /// One-off message shown over the login screen (e.g. the 18+ refusal, "age_restricted").
    @Published var notice: String?

    private var authHandle: AuthStateDidChangeListenerHandle?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        Task {
            async let version: Void = checkAppVersion()
            async let strings: Void = L10n.shared.fetchServerTranslations()
            _ = await (version, strings)
            guard route != .forceUpdate else { return }
            authHandle = Auth.auth().addStateDidChangeListener { [weak self] _, user in
                Task { @MainActor in await self?.evaluate(user) }
            }
        }
    }

    /// Decides where a (possibly) signed-in user goes.
    func evaluate(_ user: User?) async {
        guard let user else {
            uid = nil
            LegalGate.shared.reset()
            route = .signedOut
            return
        }
        // E-mail accounts must be verified first (Android signs them out again).
        let isPassword = user.providerData.contains { $0.providerID == "password" }
        if isPassword && !user.isEmailVerified {
            if route != .signedOut { route = .signedOut }
            return
        }
        uid = user.uid
        let db = Firestore.firestore()
        _ = try? await db.collection("users").document(user.uid).updateData(["locale": L10n.shared.apiLang])

        let snap = try? await db.collection("users").document(user.uid).getDocument()
        let doc = snap?.data()
        if !isPassword {
            let username = doc?["username"] as? String ?? ""
            if username.isEmpty {
                route = .needsProfile
                return
            }
        }
        // K1/M2 (real 18+): a minor / locked account is signed out with a message; an older account
        // without a birth date confirms it once (confirmAge). Unreadable doc (offline) → no prompt.
        if let doc {
            if Self.isAgeRestricted(doc) {
                restrictAge()
                return
            }
            if !Self.hasBirthDate(doc) && !UserDefaults.standard.bool(forKey: Self.ageOkKey(user.uid)) {
                route = .needsAge
                return
            }
        }
        await LegalGate.shared.check(force: true)
        PushService.shared.syncToken()
        route = .ready
    }

    func profileCompleted() {
        Task { await evaluate(Auth.auth().currentUser) }
    }

    /// AgeConfirmView: confirmAge accepted the birth date (or the old backend lacks it and the
    /// local check passed) — remembered per account so the prompt never loops.
    func ageConfirmed() {
        if let uid = Auth.auth().currentUser?.uid { UserDefaults.standard.set(true, forKey: Self.ageOkKey(uid)) }
        Task { await evaluate(Auth.auth().currentUser) }
    }

    /// Server answer "age_restricted" (bootstrapProfile / confirmAge / a locked account) or a
    /// minor account: localized message + sign-out.
    func restrictAge() {
        notice = T("safety_age_restricted")
        guard Auth.auth().currentUser != nil || route != .signedOut else { return }
        signOut()
    }

    static func ageOkKey(_ uid: String) -> String { "age_confirmed_\(uid)" }

    static func isAgeRestricted(_ d: [String: Any]) -> Bool {
        (d["ageGroup"] as? String) == "minor" || (d["ageRestricted"] as? Bool) == true
    }

    static func hasBirthDate(_ d: [String: Any]) -> Bool {
        guard let v = d["birthDate"], !(v is NSNull) else { return false }
        if let s = v as? String { return !s.trimmingCharacters(in: .whitespaces).isEmpty }
        return true
    }

    func signOut() {
        PushService.shared.clearTokenOnSignOut()
        AuthService.signOut()
        LegalGate.shared.reset()
        uid = nil
        route = .signedOut
    }

    /// Universal link: https://playtrapnow.web.app/invite?ref=XXXX
    func handle(url: URL) {
        guard url.host == AppInfo.inviteHost, url.path == AppInfo.invitePath,
              let ref = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "ref" })?.value, !ref.isEmpty else { return }
        pendingReferral = ref
        // Also offered in the profile's "friend's code" field (applyReferralCode → discount coupon).
        UserDefaults.standard.set(ref, forKey: ReferralModel.prefillKey)
    }

    // MARK: Version check (getPublicGameSettings → settings.minIosBuild / latestIosBuild)

    private func checkAppVersion() async {
        guard let data = try? await Backend.call(.getPublicGameSettings, nil, timeout: 4),
              let s = data.map("settings") else { return }
        // Store rating prompt switch (AJANDEKKOD-KARACSONY §4); missing → off.
        RatingPrompt.shared.configure(s.map("ratingPrompt") ?? data.map("ratingPrompt"))
        // Guided start + placing with a locked screen (2026-12-22); missing → both off.
        OnboardingModel.shared.configure(s)
        // Daily quests (PT4, 2026-12-22); missing → off.
        DailyQuestsModel.shared.configure(s)
        // Revenge (PT5, 2026-12-22); missing → off.
        RevengesModel.shared.configure(s)
        // Referral switch (§4 "Barát-meghívó"); missing → ask getMyReferral (it carries `enabled` too).
        ReferralModel.serverEnabled = s["referralEnabled"] as? Bool
        // Fields proposed in ios/backend-draft/README.md; absent → no prompt (fail open).
        let minBuild = s.int("minIosBuild") ?? 1
        let latest = s.int("latestIosBuild") ?? 1
        if minBuild > 1 && AppInfo.build < minBuild { route = .forceUpdate }
        else if latest > 1 && AppInfo.build < latest { softUpdateAvailable = true }
    }
}
