import Foundation
import FirebaseAuth

/// Mandatory re-acceptance of the legal documents (Terms of Use, Privacy Policy).
/// Port of Android `LegalGate.kt` — the backend (legalAcceptance.ts) is the source of truth:
/// `getLegalAcceptanceStatus` lists what is still pending, `acceptLegalDocuments` records it.
///
/// Every check fails open: a backend / network problem never locks a player out.
/// The server-side gate in the gameplay callables (admin switch) is the hard stop.
@MainActor
final class LegalGate: ObservableObject {
    static let shared = LegalGate()

    nonisolated static let errorRequired = "LEGAL_ACCEPTANCE_REQUIRED"
    nonisolated static let errorOutdated = "LEGAL_VERSION_OUTDATED"
    nonisolated static let docTerms = "terms", docPrivacy = "privacy", docPurchase = "purchase"

    struct Pending: Identifiable, Equatable {
        let doc: String
        let version: Int64
        let effectiveDate: String
        var id: String { "\(doc)_v\(version)" }
    }

    /// Non-empty → RootView covers the game with LegalGateView.
    @Published var pending: [Pending] = []

    private let recheckInterval: TimeInterval = 10 * 60
    private var lastOkAt: Date?
    private var lastServerTriggerAt: Date?

    /// Documents still to accept, or nil when the check failed (fail open).
    func fetchPending() async -> [Pending]? {
        guard Auth.auth().currentUser != nil else { return [] }
        do {
            let data = try await Backend.call(.getLegalAcceptanceStatus, [:], timeout: 8)
            return Self.parse(data["pending"])
        } catch {
            return nil
        }
    }

    /// Splash / foreground check (throttled to every 10 minutes once everything was accepted).
    func check(force: Bool = false) async {
        if !force, let ok = lastOkAt, Date().timeIntervalSince(ok) < recheckInterval { return }
        guard let list = await fetchPending() else { return }
        if list.isEmpty { markUpToDate() }
        pending = list
    }

    func accept(_ docs: [String: Int64], source: String) async throws {
        let payload: [String: Any] = [
            "docs": docs.map { ["doc": $0.key, "version": $0.value] as [String: Any] },
            "locale": L10n.shared.localeTag,
            "platform": "ios",
            "appVersion": AppInfo.version,
            "source": source,
        ]
        let data = try await Backend.call(.acceptLegalDocuments, payload)
        let rest = Self.parse(data["pending"])
        if rest.isEmpty { markUpToDate() }
        pending = rest
    }

    func markUpToDate() { lastOkAt = Date() }

    /// A gameplay callable refused the player (server gate on) → show the gate.
    func onServerRefused() {
        let now = Date()
        if let t = lastServerTriggerAt, now.timeIntervalSince(t) < 3 { return }
        lastServerTriggerAt = now
        lastOkAt = nil
        Task { await check(force: true) }
    }

    func reset() { pending = []; lastOkAt = nil }

    nonisolated static func parse(_ raw: Any?) -> [Pending] {
        ((raw as? [Any]) ?? []).compactMap { item in
            guard let m = item as? [String: Any], let doc = m["doc"] as? String,
                  let v = (m["version"] as? NSNumber)?.int64Value, v >= 1 else { return nil }
            return Pending(doc: doc, version: v, effectiveDate: m["effectiveDate"] as? String ?? "")
        }
    }

    nonisolated static func isRequiredError(_ error: Error) -> Bool { matches(error, errorRequired) }
    nonisolated static func isOutdatedError(_ error: Error) -> Bool { matches(error, errorOutdated) }

    nonisolated private static func matches(_ error: Error, _ code: String) -> Bool {
        let f = FunctionsFailure(error)
        guard f.isFailedPrecondition else { return false }
        if f.message.trimmingCharacters(in: .whitespaces) == code { return true }
        return (f.details as? [String: Any])?["code"] as? String == code
    }
}

/// A published legal document (getLegalDocument).
struct LegalDocument {
    var exists = false
    var title = ""
    var content = ""
    var version: Int64 = 0
    var effectiveDate = ""

    static func fetch(_ doc: String) async throws -> LegalDocument {
        let d = try await Backend.call(.getLegalDocument, [
            "doc": doc, "locale": L10n.shared.localeTag, "platform": "ios",
        ])
        let published = LegalDocument(exists: d.bool("exists"), title: d.string("title"), content: d.string("content"),
                                       version: d.int64("version") ?? 0, effectiveDate: d.string("effectiveDate"))
        if published.exists || doc != LegalGate.docTerms { return published }
        // Until the new Terms are published the old admin text (getTermsAndConditions) stays in use.
        if let legacy = try? await Backend.call(.getTermsAndConditions, ["locale": L10n.shared.apiLang]),
           legacy.bool("exists"), !legacy.string("content").isEmpty {
            let v = legacy.int64("version") ?? Int64(legacy.string("version")) ?? 0
            return LegalDocument(exists: true, title: legacy.string("title"), content: legacy.string("content"),
                                 version: v, effectiveDate: "")
        }
        return published
    }
}
