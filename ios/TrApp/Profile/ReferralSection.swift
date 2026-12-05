import SwiftUI
import UIKit
import FirebaseAuth

/// "Invite friends" card on the profile (AJANDEKKOD-KARACSONY-FUNKCIOK-2026-12-05 §4 "Barát-meghívó"):
/// own permanent code + counts + share sheet from `getMyReferral()` → { code, referredBy, invitedCount,
/// rewardedCount, shareUrl, enabled, inviteeDiscountPercent, rewardMonths }, and – in the first 7 days
/// of the account, while no friend's code was added (`referredBy` null) – a "friend's code" field
/// (`applyReferralCode({code, deviceId})`). The whole section stays hidden while referral is switched
/// off (`enabled` false, `settings.referralEnabled` false, or the backend does not have it yet).
/// Nothing here points to buying on the website.
/// Loaded by ProfileView's `.task` (a hidden section has no view to hang a task on).
@MainActor
final class ReferralModel: ObservableObject {
    struct Info: Equatable {
        let code, shareUrl: String
        let invited, rewarded: Int
        /// The inviter's code this player already applied (nil → the friend-code field may show).
        var referredBy: String?
        let inviteeDiscountPercent, rewardMonths: Int
    }

    /// getPublicGameSettings → settings.referralEnabled (Session.checkAppVersion); false skips the call.
    static var serverEnabled: Bool?

    /// Code from an invite link (playtrapnow.web.app/invite?ref=…), offered in the friend-code field.
    static let prefillKey = "referral_prefill_code"
    /// `coupon_issue_failed`: the friend link is saved (referredBy is set) but the coupon is not –
    /// the field stays for this code so a later retry can collect it.
    static let retryKey = "referral_retry_code"
    static var retryCode: String? { UserDefaults.standard.string(forKey: retryKey) }

    @Published private(set) var info: Info?

    func load() async {
        guard Self.serverEnabled != false else { info = nil; return }
        // Any failure (not deployed, switched off, …) keeps the card hidden.
        guard let r = try? await Backend.call(.getMyReferral) else { info = nil; return }
        let code = r.string("code")
        guard r["enabled"] as? Bool ?? true, r["ok"] as? Bool ?? true, !code.isEmpty else { info = nil; return }
        let referredBy = r.str("referredBy").flatMap { $0.isEmpty ? nil : $0 }
        info = Info(code: code, shareUrl: r.string("shareUrl"),
                    invited: r.int("invitedCount") ?? 0, rewarded: r.int("rewardedCount") ?? 0,
                    referredBy: referredBy,
                    inviteeDiscountPercent: r.int("inviteeDiscountPercent") ?? 0,
                    rewardMonths: r.int("rewardMonths") ?? 0)
        if let referredBy, referredBy != Self.retryCode {
            UserDefaults.standard.removeObject(forKey: Self.prefillKey)
            UserDefaults.standard.removeObject(forKey: Self.retryKey)
        }
    }

    func markApplied(_ code: String) {
        info?.referredBy = code
        UserDefaults.standard.removeObject(forKey: Self.prefillKey)
        UserDefaults.standard.removeObject(forKey: Self.retryKey)
    }
}

struct ReferralSection: View {
    @ObservedObject var model: ReferralModel
    /// users/{uid}.createdAtEpochMs; Auth metadata is the fallback.
    let accountCreated: Date?
    @State private var friendCode = UserDefaults.standard.string(forKey: ReferralModel.prefillKey) ?? ""
    @State private var applying = false
    @State private var applyError: String?
    @State private var result: Applied?

    /// applyReferralCode success: { couponCode, discountPercent, validUntil (ISO) }.
    struct Applied: Equatable {
        let couponCode: String
        let discountPercent: Int
        let validUntil: Date?
    }

    private static let friendCodeDays: TimeInterval = 7 * 86_400

    private func canEnterFriendCode(_ info: ReferralModel.Info) -> Bool {
        guard info.referredBy == nil || info.referredBy == ReferralModel.retryCode,
              let created = accountCreated ?? Auth.auth().currentUser?.metadata.creationDate else { return false }
        return Date().timeIntervalSince(created) < Self.friendCodeDays
    }

    var body: some View {
        if let info = model.info {
            Section {
                LabeledContent(T("invite_code_label")) {
                    Button {
                        UIPasteboard.general.string = info.code
                        Toaster.shared.show(T("invite_code_copied"))
                    } label: {
                        Label(info.code, systemImage: "doc.on.doc").font(.body.monospaced().bold())
                    }
                    .foregroundStyle(Radar.accent)
                }
                Text(T("ios_referral_stats", info.invited, info.rewarded))
                    .font(.caption).foregroundStyle(Radar.textSec)
                Text(hint(info)).font(.caption).foregroundStyle(Radar.textMuted)
                ShareLink(item: T("invite_default_message", info.shareUrl.isEmpty ? info.code : info.shareUrl)) {
                    Label(T("invite_share_cta"), systemImage: "square.and.arrow.up")
                }
                if let result { appliedRows(result) }
                else if canEnterFriendCode(info) { friendCodeRows }
            } header: { Text(T("invite_title")) }
        }
    }

    private func hint(_ info: ReferralModel.Info) -> String {
        guard info.inviteeDiscountPercent > 0, info.rewardMonths > 0 else { return T("ios_referral_hint") }
        return T("ios_referral_hint_detail", info.inviteeDiscountPercent, info.rewardMonths)
    }

    @ViewBuilder private func appliedRows(_ r: Applied) -> some View {
        Text(T("ios_referral_applied")).font(.subheadline).foregroundStyle(Radar.safe)
        if !r.couponCode.isEmpty {
            LabeledContent(T("ios_referral_your_coupon")) {
                Button {
                    UIPasteboard.general.string = r.couponCode
                    Toaster.shared.show(T("invite_code_copied"))
                } label: {
                    Label(r.couponCode, systemImage: "doc.on.doc").font(.body.monospaced().bold())
                }
                .foregroundStyle(Radar.accent)
            }
            if r.discountPercent > 0 || r.validUntil != nil {
                Text(T("ios_referral_coupon_detail", r.discountPercent,
                       r.validUntil?.formatted(.dateTime.year().month().day().locale(L10n.shared.locale)) ?? "–"))
                    .font(.caption).foregroundStyle(Radar.textSec)
            }
            Button(T("coupon_buy")) { DeepLinks.shared.openSubscription(packageId: nil, code: r.couponCode) }
        }
    }

    @ViewBuilder private var friendCodeRows: some View {
        HStack {
            TextField(T("ios_referral_friend_code"), text: $friendCode)
                .textInputAutocapitalization(.never)   // codes are case-sensitive
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .onSubmit { Task { await apply() } }
            Button {
                Task { await apply() }
            } label: {
                if applying { ProgressView() } else { Text(T("ios_referral_apply")) }
            }
            .disabled(applying || Self.clean(friendCode) == nil)
        }
        if let applyError {
            Text(applyError).font(.caption).foregroundStyle(Radar.trapSoft)
        }
    }

    /// Trim only: referral codes are case-sensitive and may contain `_` and `-` (server max 32).
    static func clean(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t.count > 32 || t.contains("/") ? nil : t
    }

    private func apply() async {
        guard !applying, let code = Self.clean(friendCode) else { return }
        friendCode = code
        applyError = nil
        applying = true
        defer { applying = false }
        var data: [String: Any] = ["code": code]
        // Same device = same invitee (server hashes it): identifierForVendor.
        if let deviceId = UIDevice.current.identifierForVendor?.uuidString { data["deviceId"] = deviceId }
        do {
            let r = try await Backend.call(.applyReferralCode, data)
            guard r.bool("ok") else {
                let reason = r.str("reason")
                applyError = Self.reasonText(reason)
                // Already linked to a friend (or paid): the field has no use any more.
                if reason == "coupon_issue_failed" {
                    UserDefaults.standard.set(code, forKey: ReferralModel.retryKey)
                } else if reason == "already_applied" || reason == "paid_already" || reason == "window_over" {
                    UserDefaults.standard.removeObject(forKey: ReferralModel.prefillKey)
                    UserDefaults.standard.removeObject(forKey: ReferralModel.retryKey)
                }
                return
            }
            let until = r.str("validUntil").flatMap { Self.iso.date(from: $0) ?? Self.isoPlain.date(from: $0) }
            result = Applied(couponCode: r.string("couponCode"), discountPercent: r.int("discountPercent") ?? 0,
                             validUntil: until)
            model.markApplied(code)
        } catch {
            let f = FunctionsFailure(error)
            applyError = f.code == .resourceExhausted ? T("error_too_many_attempts") : ServerErrorText.of(error)
        }
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    /// applyReferralCode `{ok:false, reason}` (backend referral.ts ApplyResult).
    static func reasonText(_ reason: String?) -> String {
        switch reason ?? "" {
        case "invalid_code": return T("ios_referral_err_invalid")
        case "self": return T("ios_referral_err_self")
        case "already_applied": return T("ios_referral_err_used")
        case "device_used", "email_used": return T("ios_referral_err_device")
        case "window_over": return T("ios_referral_err_expired")
        case "paid_already": return T("ios_referral_err_paid")
        case "disabled": return T("ios_referral_err_unavailable")
        // The friend link is saved; the coupon is issued on a retry (after ~2 minutes).
        case "coupon_issue_failed": return T("ios_referral_err_coupon_later")
        default: return T("error_generic_retry")
        }
    }
}
