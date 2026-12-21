import Foundation
import StoreKit
import CryptoKit
import FirebaseAuth

/// StoreKit 2 subscriptions. iOS counterpart of Android Play Billing (SubscriptionActivity +
/// verifyPlayPurchase). The membership itself (users/{uid}.levelId) is ALWAYS set by the server:
/// the app only forwards the signed transaction (JWS) to `verifyAppStorePurchase`, and the
/// App Store Server Notifications v2 endpoint keeps renewals / expiries / refunds in sync.
/// Draft of both functions: ios/backend-draft/appStoreBilling.ts (not deployed).
@MainActor
final class StoreService: ObservableObject {
    static let shared = StoreService()

    enum Outcome { case active, pending, cancelled }

    /// A coupon reserved by validateCoupon, bought as an App Store promotional offer
    /// (docs/KUPONOK-ES-HIRLEVEL-2026-12-05.md §2–3). The offer itself (offerId per discount tier)
    /// is created by hand in App Store Connect.
    struct CouponOffer: Equatable {
        let reservationId: String
        let offerId: String
        /// `store.iosSignature` from validateCoupon (same shape as getIosPromotionalOfferSignature),
        /// signed for `productId`; used once, then a fresh signature is fetched.
        var signature: OfferSignature? = nil
    }

    /// StoreKit 1-style promotional-offer signature (keyId / nonce / timestamp / base64 ES256).
    /// The server also returns a StoreKit 2 `jws`; the JWS purchase option needs iOS 18.4+, the
    /// app supports iOS 17, so this form is used everywhere.
    struct OfferSignature: Equatable {
        let productId, offerId, keyId: String
        let nonce: UUID
        let timestamp: Int
        let signature: Data

        init?(_ m: [String: Any]?) {
            guard let m, let keyId = m.str("keyId"), !keyId.isEmpty,
                  let nonce = m.str("nonce").flatMap(UUID.init(uuidString:)),
                  let timestamp = m.int("timestamp"),
                  let sig = m.str("signature").flatMap({ Data(base64Encoded: $0) }) else { return nil }
            productId = m.string("productId"); offerId = m.string("offerId")
            self.keyId = keyId; self.nonce = nonce; self.timestamp = timestamp; signature = sig
        }
    }

    /// J4 (VEDELEM-ATNEZES-2026-12-06): the buyer's express request for immediate performance and
    /// acknowledgement that the 14-day withdrawal right is thereby lost (ticked in SubscriptionView
    /// before the purchase sheet). Sent with verifyAppStorePurchase as withdrawalWaiverAccepted /
    /// withdrawalWaiverAt (ISO 8601) / withdrawalWaiverLocale; the server stores it on the purchase
    /// record and confirms it by e-mail. Kept per product until the server accepted the transaction,
    /// so an Ask-to-Buy approval or a re-delivered transaction still carries it.
    struct WithdrawalWaiver: Equatable {
        let at: Date
        let locale: String
    }

    private static let waiverKeyPrefix = "withdrawal_waiver_"

    private static func storeWaiver(_ w: WithdrawalWaiver, productId: String) {
        UserDefaults.standard.set(["at": w.at.timeIntervalSince1970, "locale": w.locale] as [String: Any],
                                  forKey: waiverKeyPrefix + productId)
    }

    private static func storedWaiver(productId: String) -> WithdrawalWaiver? {
        guard let m = UserDefaults.standard.dictionary(forKey: waiverKeyPrefix + productId),
              let at = m["at"] as? Double, let locale = m["locale"] as? String else { return nil }
        return WithdrawalWaiver(at: Date(timeIntervalSince1970: at), locale: locale)
    }

    private static func clearWaiver(productId: String) {
        UserDefaults.standard.removeObject(forKey: waiverKeyPrefix + productId)
    }

    private static func isoString(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    @Published private(set) var products: [String: Product] = [:]
    @Published private(set) var purchasingProductId: String?
    private var updatesTask: Task<Void, Never>?

    /// Listens for transactions that arrive outside a purchase sheet (renewals, Ask to Buy,
    /// purchases on another device, unfinished transactions from a previous launch).
    func start() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                _ = try? await self?.handle(result, packageId: nil)
            }
        }
    }

    func loadProducts(_ ids: [String]) async {
        let missing = Set(ids).subtracting(products.keys).filter { !$0.isEmpty }
        guard !missing.isEmpty, let list = try? await Product.products(for: missing) else { return }
        for p in list { products[p.id] = p }
    }

    /// With `coupon`: the server signs the promotional offer (getIosPromotionalOfferSignature,
    /// which also keeps the reservation alive), the reservation goes along with the JWS to
    /// verifyAppStorePurchase, and a cancel / failure releases it (releaseCouponReservation).
    func purchase(productId: String, packageId: String, coupon: CouponOffer? = nil,
                  waiver: WithdrawalWaiver? = nil) async throws -> Outcome {
        guard let product = products[productId] else { throw StoreError.productUnavailable }
        guard let token = Self.appAccountToken() else { throw StoreError.notSignedIn }
        purchasingProductId = productId
        defer { purchasingProductId = nil }
        if let waiver { Self.storeWaiver(waiver, productId: productId) }
        var options: Set<Product.PurchaseOption> = [.appAccountToken(token)]
        if let coupon {
            do {
                options.insert(try await promotionalOffer(coupon, productId: productId, token: token))
            } catch {
                Self.release(coupon)
                throw error
            }
        }
        let result: Product.PurchaseResult
        do {
            result = try await product.purchase(options: options)
        } catch {
            if let coupon { Self.release(coupon) }
            Self.clearWaiver(productId: productId)
            throw error
        }
        switch result {
        case .success(let r):
            return try await handle(r, packageId: packageId, reservationId: coupon?.reservationId) ? .active : .pending
        case .pending:
            return .pending   // Ask to Buy: the reservation expires on the server if it never completes
        case .userCancelled:
            if let coupon { Self.release(coupon) }
            Self.clearWaiver(productId: productId)
            return .cancelled
        @unknown default:
            if let coupon { Self.release(coupon) }
            Self.clearWaiver(productId: productId)
            return .cancelled
        }
    }

    private func promotionalOffer(_ c: CouponOffer, productId: String, token: UUID) async throws -> Product.PurchaseOption {
        if let s = c.signature, s.productId == productId, s.offerId == c.offerId {
            return .promotionalOffer(offerID: c.offerId, keyID: s.keyId, nonce: s.nonce,
                                     signature: s.signature, timestamp: s.timestamp)
        }
        let r: [String: Any]
        do {
            r = try await Backend.call(.getIosPromotionalOfferSignature, [
                "reservationId": c.reservationId, "productId": productId, "offerId": c.offerId,
                "appAccountToken": token.uuidString.lowercased(),
            ])
        } catch {
            // failed-precondition "ios_offer_signing_not_configured": the IAP key is not set up yet.
            // Other coupon errors (reservation_not_active / _not_found / _wrong_platform,
            // offer_mismatch, product_mismatch, app_account_token_mismatch): redeem again.
            let f = FunctionsFailure(error)
            if f.message.contains("ios_offer_signing_not_configured") { throw StoreError.couponNotReady }
            switch f.code {
            case .failedPrecondition?, .notFound?, .permissionDenied?: throw StoreError.couponFailed
            default: throw error
            }
        }
        guard let s = OfferSignature(r) else { throw StoreError.couponNotReady }
        return .promotionalOffer(offerID: c.offerId, keyID: s.keyId, nonce: s.nonce, signature: s.signature, timestamp: s.timestamp)
    }

    static func release(_ c: CouponOffer) {
        Backend.fire(.releaseCouponReservation, ["reservationId": c.reservationId])
    }

    /// "Restore purchases" (required by App Review): syncs with the App Store and re-sends
    /// every current entitlement to the server.
    func restore() async throws -> Bool {
        try await AppStore.sync()
        var any = false
        var firstError: Error?
        for await result in Transaction.currentEntitlements {
            do {
                if try await handle(result, packageId: nil) { any = true }
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        // Nothing restored but the server refused something (e.g. it belongs to another account):
        // say why instead of "No purchases to restore".
        if !any, let firstError { throw firstError }
        return any
    }

    /// Sends the JWS to the server; finishes the transaction only once the server accepted it,
    /// so a network error means StoreKit re-delivers it on the next launch.
    @discardableResult
    private func handle(_ result: VerificationResult<Transaction>, packageId: String?,
                        reservationId: String? = nil) async throws -> Bool {
        guard case .verified(let tx) = result else { throw StoreError.unverified }
        guard Auth.auth().currentUser != nil else { return false }
        var data: [String: Any] = [
            "signedTransaction": result.jwsRepresentation,
            "transactionId": String(tx.id),
            "originalTransactionId": String(tx.originalID),
            "productId": tx.productID,
        ]
        if let packageId { data["packageId"] = packageId }
        // Coupon: the server compares the transaction's offer with the reserved one, then
        // completes (or releases) the reservation — settleStoreCouponReservation in coupons.ts.
        if let reservationId { data["reservationId"] = reservationId }
        if let offerId = tx.offerID { data["offerId"] = offerId }
        // J4: the waiver ticked before this purchase (only for the first purchase, not renewals).
        let waiver = Self.storedWaiver(productId: tx.productID)
        // Window: from 10 min before the tick (clock skew) to 7 days after (Ask to Buy approval).
        if let waiver, tx.purchaseDate >= waiver.at.addingTimeInterval(-600),
           tx.purchaseDate <= waiver.at.addingTimeInterval(7 * 86_400) {
            data["withdrawalWaiverAccepted"] = true
            data["withdrawalWaiverAt"] = Self.isoString(waiver.at)
            data["withdrawalWaiverLocale"] = waiver.locale
        }
        let r: [String: Any]
        do {
            r = try await Backend.call(.verifyAppStorePurchase, data)
        } catch {
            let failure = Self.verifyFailure(error)
            // A transaction the server can never accept is finished, otherwise StoreKit would
            // re-deliver it on every launch. Restore still sees it (currentEntitlements), so it can
            // be granted later from the right account. Transient / setup errors keep it unfinished.
            if failure.finish {
                await tx.finish()
                Self.clearWaiver(productId: tx.productID)
            }
            throw failure.error
        }
        await tx.finish()
        if waiver != nil { Self.clearWaiver(productId: tx.productID) }
        // Contract (AJANDEKKOD-KARACSONY §6): { ok, levelId, membershipExpiresAt (ms), couponApplied,
        // alreadyProcessed? } – alreadyProcessed (the same transaction again, e.g. restore or a
        // re-delivery) is a success like the first time. `active` is still accepted from the old draft.
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return r.bool("active") || (r.bool("ok") && (r.int64("membershipExpiresAt") ?? 0) > nowMs)
    }

    /// verifyAppStorePurchase errors (§6.4) → user message + whether the transaction is finished.
    ///  - permission-denied: invalid_transaction | wrong_bundle | app_account_token_mismatch |
    ///    "Purchase belongs to another account." → permanent, finished.
    ///  - failed-precondition: transaction_revoked | transaction_expired → permanent, finished;
    ///    product_mismatch | unknown_product | app_store_api_not_configured → server setup, kept.
    ///  - not-found (transaction_not_found), unavailable, invalid-argument, network → kept (retried).
    private static func verifyFailure(_ error: Error) -> (error: Error, finish: Bool) {
        let f = FunctionsFailure(error)
        let m = f.message
        func has(_ s: String) -> Bool { m.range(of: s, options: .caseInsensitive) != nil }
        switch f.code {
        case .permissionDenied?:
            if has("app_account_token_mismatch") || has("another account") { return (StoreError.otherAccount, true) }
            return (StoreError.invalidPurchase, true)
        case .failedPrecondition?:
            if has("transaction_revoked") { return (StoreError.revoked, true) }
            if has("transaction_expired") { return (StoreError.expired, true) }
            return (StoreError.verifyLater, false)
        case .unauthenticated?, .resourceExhausted?:
            return (error, false)
        case nil:
            return (error, false)   // network etc.: the generic network text
        default:
            return (StoreError.verifyLater, false)
        }
    }

    /// appAccountToken must be a UUID; Firebase uids are not. Deterministic UUID from the uid
    /// (SHA-256 of "trapp:" + uid, first 16 bytes, RFC 4122 version/variant bits) — the server
    /// recomputes it and rejects a transaction that belongs to another player.
    static func appAccountToken(uid: String? = Auth.auth().currentUser?.uid) -> UUID? {
        guard let uid, !uid.isEmpty else { return nil }
        var b = Array(SHA256.hash(data: Data("trapp:\(uid)".utf8)).prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50   // version 5 style (name-based)
        b[8] = (b[8] & 0x3F) | 0x80   // RFC 4122 variant
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    enum StoreError: LocalizedError {
        case productUnavailable, notSignedIn, unverified, couponNotReady, couponFailed
        /// verifyAppStorePurchase refusals (see verifyFailure).
        case otherAccount, invalidPurchase, revoked, expired, verifyLater

        /// Localization key (ServerErrorText shows it).
        var textKey: String {
            switch self {
            case .couponNotReady: return "ios_coupon_offer_unavailable"
            case .couponFailed: return "coupon_err_generic"
            case .productUnavailable: return "ios_not_on_app_store"
            case .notSignedIn, .unverified: return "error_generic_retry"
            case .otherAccount: return "ios_purchase_other_account"
            case .invalidPurchase: return "ios_purchase_invalid"
            case .revoked: return "ios_purchase_revoked"
            case .expired: return "ios_purchase_expired"
            case .verifyLater: return "ios_purchase_verify_later"
            }
        }
        var errorDescription: String? { T(textKey) }
    }
}
