import Foundation
import FirebaseFunctions

/// Every Cloud Function the iOS client calls (region europe-west1), named exactly as on the server.
/// Mirrors the Android `getHttpsCallable("…")` calls — see ios/PARITY.md for the full mapping.
enum Fn: String, CaseIterable {
    // Auth / registration
    case checkUsernameAvailability, bootstrapProfile, claimReferral
    case sendEmailVerificationCustom, recordVerificationSent, sendPasswordResetCustom, syncMyEmailVerification
    // Legal
    case getLegalAcceptanceStatus, acceptLegalDocuments, getLegalDocument, getTermsAndConditions
    // Settings / i18n
    case getPublicGameSettings, getAppTranslations
    // Game: location, placement, disarm
    case updatePlayerLocation, trackUserPresence, triggerFirstLoginTrapGen
    case startTrapPlacement, tapTrapPlacement, cancelTrapPlacement
    case revealNearbyTrap, startTrapDisarm, tapTrapDisarm, cancelTrapDisarm, disarmAndCollectTrap
    case getMyTrapInventory, getUserInventory, useCard, applyRefillAdReward
    case listTrapDefinitions   // trap catalog incl. `assets` (scene pictures), loaded only when needed
    case setHomeBase, removeHomeBase
    case claimLoginReward, claimHourlyDay1Reward
    // Profile / ranking / points
    case updateProfile, setMyUsername, deleteMyAccount
    case getGlobalLeaderboard, getFriendsLeaderboard, getMyRankSummary
    case getMyAchievements, getPointsConfig, getPointsLeaderboard
    // Inbox: messages + support
    case listMyConversations, getConversationThread, sendDirectMessageToUid, getOrCreateConversation
    case listMySupportTickets, getSupportTicketThread, createSupportTicket, replyToSupportTicket
    case markNewsOpened
    case getActivePromos, logPromoEvent   // in-game promos (backend/functions/src/promos.ts)
    // Social (partly ported — see PARITY.md)
    case sendFriendRequest, generateInviteLink
    // Store
    case getAvailablePackages, getMySubscription
    case validateCoupon, getIosPromotionalOfferSignature, releaseCouponReservation   // coupons (contract: docs/KUPONOK-ES-HIRLEVEL-2026-12-05.md)
    case verifyAppStorePurchase   // backend appStore.ts (AJANDEKKOD-KARACSONY §3), not deployed yet
    // AJANDEKKOD-KARACSONY-FUNKCIOK-2026-12-05 §3–4 (nearbyTraps.ts written, referral.ts not yet):
    case getNearbyTraps, getMyReferral, applyReferralCode
    case setWeeklyDigestOptOut, setNewsletterOptIn
    // VEDELEM-ATNEZES-2026-12-06: age gate (K1/M2), block + report (J3)
    case getMyOnboarding, saveMyOnboarding   // guided first 5 minutes (2026-12-22, onboarding.ts)
    case getDailyQuests, swapDailyQuest, claimDailyQuestBonus   // daily quests (2026-12-22, dailyQuests.ts)
    case getMyRevenges   // revenge (PT5, 2026-12-22, revenge.ts)
    case getMySeason   // monthly season (PT7, 2026-12-22, seasons.ts)
    case getShareInfo, recordShare   // sharing (PT8, 2026-12-22, sharing.ts)
    case confirmAge, blockUser, unblockUser, listBlockedUsers, reportUser
}

/// Thin async wrapper around Firebase callable functions.
/// Responses are untyped dictionaries, exactly like on Android (`result.getData() as Map`).
enum Backend {
    static let region = "europe-west1"
    static var functions: Functions { Functions.functions(region: region) }

    @discardableResult
    static func call(_ fn: Fn, _ data: [String: Any]? = nil, timeout: TimeInterval = 70) async throws -> [String: Any] {
        let callable = functions.httpsCallable(fn.rawValue)
        callable.timeoutInterval = timeout
        do {
            let result = try await callable.call(data ?? [:])
            return result.data as? [String: Any] ?? [:]
        } catch {
            // A gameplay callable refused us because new legal versions must be accepted first.
            if LegalGate.isRequiredError(error) {
                await LegalGate.shared.onServerRefused()
            }
            // K1/M2: the account is under 18 / locked → message + sign-out, wherever it surfaces.
            let f = FunctionsFailure(error)
            if f.code == .failedPrecondition, f.message == "age_restricted" {
                await Session.shared.restrictAge()
            }
            throw error
        }
    }

    /// Fire-and-forget variant for non-critical calls (presence, analytics-like pings).
    static func fire(_ fn: Fn, _ data: [String: Any]? = nil) {
        Task { _ = try? await call(fn, data) }
    }
}

/// Details of a failed callable: code + server message (`HttpsError.message`).
struct FunctionsFailure {
    let code: FunctionsErrorCode?
    let message: String
    let details: Any?

    init(_ error: Error) {
        let ns = error as NSError
        if ns.domain == FunctionsErrorDomain {
            code = FunctionsErrorCode(rawValue: ns.code)
            details = ns.userInfo[FunctionsErrorDetailsKey]
        } else {
            code = nil
            details = nil
        }
        message = ns.localizedDescription
    }

    var isFailedPrecondition: Bool { code == .failedPrecondition }

    /// Network / server hiccup that is worth retrying (no answer from the function at all, or a
    /// temporary code); the other codes are final answers of the server.
    var isTransient: Bool {
        guard let code else { return true }
        switch code {
        case .unavailable, .deadlineExceeded, .internal, .unknown, .aborted, .cancelled, .resourceExhausted: return true
        default: return false
        }
    }

    /// `HttpsError.details` as a map (the SDK hands it over decoded: NSDictionary / NSNumber).
    var detailsMap: [String: Any] { details as? [String: Any] ?? [:] }
    /// Machine-readable refusal reason, e.g. `details = {reason: "safe_place_limit", value: 2}` (12-07).
    var reason: String? { detailsMap.str("reason") }
    /// The number that goes with `reason` (limit, metres, …).
    var reasonValue: Double? { detailsMap.double("value") }
}

// MARK: - Untyped response helpers (server maps → Swift values)

extension Dictionary where Key == String, Value == Any {
    func str(_ k: String) -> String? { self[k] as? String }
    func string(_ k: String, _ def: String = "") -> String { (self[k] as? String) ?? def }
    func int(_ k: String) -> Int? { (self[k] as? NSNumber)?.intValue }
    func double(_ k: String) -> Double? { (self[k] as? NSNumber)?.doubleValue }
    func int64(_ k: String) -> Int64? { (self[k] as? NSNumber)?.int64Value }
    func bool(_ k: String) -> Bool { (self[k] as? Bool) ?? (self[k] as? NSNumber)?.boolValue ?? false }
    func map(_ k: String) -> [String: Any]? { self[k] as? [String: Any] }
    func list(_ k: String) -> [[String: Any]] { (self[k] as? [Any])?.compactMap { $0 as? [String: Any] } ?? [] }
    func date(_ k: String) -> Date? { int64(k).map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) } }
}
