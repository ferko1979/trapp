import Foundation
import FirebaseAuth
import FirebaseFunctions

/// Player-facing text for a failed server call, in the app language.
/// Port of Android `ServerErrorText.kt`: the backend answers with English sentences or short
/// codes ("inside-trap-zone:25", "closer:5:30:25"); known ones map to string keys, nothing raw
/// is ever shown — anything unrecognised falls back to a localized generic message.
enum ServerErrorText {
    struct Res { let key: String; var args: [CVarArg] = [] }

    static func of(_ error: Error?, fallback: String = "error_generic_retry") -> String {
        let res = resolve(error) ?? Res(key: fallback)
        return res.args.isEmpty ? T(res.key) : String(format: T(res.key), locale: L10n.shared.locale, arguments: res.args)
    }

    static func ofMessage(_ msg: String?, fallback: String = "error_generic_retry") -> String {
        let res = resolveMessage(msg) ?? Res(key: fallback)
        return res.args.isEmpty ? T(res.key) : String(format: T(res.key), locale: L10n.shared.locale, arguments: res.args)
    }

    static func resolve(_ error: Error?) -> Res? {
        guard let error else { return nil }
        if LegalGate.isRequiredError(error) { return Res(key: "legal_gate_required_error") }
        if let store = error as? StoreService.StoreError { return Res(key: store.textKey) }
        let ns = error as NSError

        if ns.domain == FunctionsErrorDomain {
            let f = FunctionsFailure(error)
            if f.reason == CaptureStop.reason, let until = f.detailsMap.date("untilEpochMs") {
                return Res(key: "capture_stop_banner", args: [durationText(max(1, CaptureStop.secondsLeft(until)))])
            }
            if let r = resolveMessage(ns.localizedDescription) { return r }
            switch FunctionsErrorCode(rawValue: ns.code) {
            case .unavailable?, .deadlineExceeded?: return Res(key: "error_network")
            case .unauthenticated?: return Res(key: "error_sign_in_again")
            case .permissionDenied?: return Res(key: "error_permission_denied")
            case .resourceExhausted?: return Res(key: "error_too_many_attempts")
            default: return nil
            }
        }
        if ns.domain == AuthErrors.domain {
            switch AuthErrorCode(rawValue: ns.code) {
            case .networkError?: return Res(key: "error_network")
            case .tooManyRequests?: return Res(key: "error_too_many_attempts")
            case .emailAlreadyInUse?: return Res(key: "error_email_in_use")
            case .weakPassword?: return Res(key: "error_password_too_short")
            case .requiresRecentLogin?: return Res(key: "ios_delete_reauth")
            default: return nil   // caller's fallback (e.g. "Login failed.")
            }
        }
        if ns.domain == NSURLErrorDomain { return Res(key: "error_network") }
        return resolveMessage(ns.localizedDescription)
    }

    static func resolveMessage(_ msg: String?) -> Res? {
        let m = (msg ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if m.isEmpty { return nil }
        func has(_ s: String) -> Bool { m.range(of: s, options: .caseInsensitive) != nil }

        if m == LegalGate.errorRequired { return Res(key: "legal_gate_required_error") }
        if m == "age_restricted" { return Res(key: "safety_age_restricted") }
        if m.hasPrefix("inside-trap-zone") || has("inside the trap zone") { return Res(key: "error_inside_trap_zone") }
        if m.hasPrefix("closer:") {
            let needed = Int(m.split(separator: ":").dropFirst().first ?? "") ?? 0
            return needed > 0 ? Res(key: "error_too_far_to_disassemble_detail", args: [needed]) : Res(key: "error_too_far_to_disassemble")
        }
        if has("Reveal the trap first") { return Res(key: "label_reveal_first") }
        if has("Trap not found") { return Res(key: "error_trap_gone") }
        if has("session not found") { return Res(key: "error_session_expired") }
        if has("different age group") { return Res(key: "error_trap_other_age_group") }
        if has("No trap of this type available") { return Res(key: "error_no_traps") }
        if has("too far away") {
            if let n = firstInt(m, pattern: #"You are (\d+) m too far"#) { return Res(key: "error_target_far", args: [n]) }
            return Res(key: "error_too_far_to_place")
        }
        if has("Space your traps out") || has("trap(s) within") { return Res(key: "error_too_many_traps_nearby") }
        if has("quota was reduced") { return Res(key: "error_quota_penalty") }
        if has("No more placements available today") || has("No traps available for today") {
            return Res(key: "error_no_traps_daily_limit")
        }
        if has("of your chosen home base") {
            return Res(key: "error_home_base_too_far", args: [firstInt(m, pattern: #"You are (\d+)m away"#) ?? 0])
        }
        if has("Player location not available") { return Res(key: "error_location_unavailable") }
        if has("Username is already taken") { return Res(key: "error_username_taken") }
        if has("Already friends") { return Res(key: "msg_already_friends") }
        if has("Cannot friend yourself") || has("Cannot message yourself") { return Res(key: "error_cannot_target_self") }
        if has("user not found") || has("Username not found") || has("Recipient not found") { return Res(key: "error_user_not_found") }
        if has("Too many attempts") { return Res(key: "error_too_many_attempts") }
        if has("Authentication required") || has("Login required") || has("Must be signed in") { return Res(key: "error_sign_in_again") }
        return nil
    }

    private static func firstInt(_ s: String, pattern: String) -> Int? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return Int(s[r])
    }
}
