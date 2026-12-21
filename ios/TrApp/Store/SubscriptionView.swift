import SwiftUI
import StoreKit

/// Premium packages (Android SubscriptionActivity, App Store variant).
/// Only packages with an `appStoreProductId` can be bought on iOS — no external payment links
/// (Revolut / Stripe) on iOS, App Review guideline 3.1.1.
/// Coupon codes (docs/KUPONOK-ES-HIRLEVEL-2026-12-05.md §1–3): validateCoupon reserves the price,
/// the purchase uses the matching App Store promotional offer (signed by the server).
struct SubscriptionView: View {
    struct Package: Identifiable {
        let id, name, description, duration, levelId, levelName, appStoreProductId: String
        let trialDays, bagKg, dailyTraps, radius, speed: Int
        /// Annual plan (AJANDEKKOD-KARACSONY §4 "Éves csomag"): shown behind the Monthly ↔ Yearly toggle.
        var isYearly: Bool { duration == "1y" || duration == "12m" }
        init(_ m: [String: Any]) {
            id = m.string("id"); name = m.string("name"); description = m.string("description")
            duration = m.string("duration", "1m"); levelId = m.string("levelId"); levelName = m.string("levelName")
            appStoreProductId = m.string("appStoreProductId").trimmingCharacters(in: .whitespaces)
            trialDays = m.int("trialDays") ?? 0; bagKg = Int(m.double("levelBagKg") ?? 0)
            dailyTraps = m.int("levelDailyTraps") ?? 0; radius = m.int("levelRadiusMeters") ?? 0
            speed = m.int("levelSpeedPercent") ?? 0
        }
    }
    /// A coupon the server accepted for one package (validateCoupon, platform "ios").
    struct Coupon: Equatable {
        let code, packageId, reservationId, offerId, currency: String
        let appliedPercent: Int
        let priceAfter: Int?          // minor units (fallback when StoreKit has no offer price)
        let reservedUntil: Date?
        let signature: StoreService.OfferSignature?   // store.iosSignature, saves a second call
        var storeOffer: StoreService.CouponOffer {
            .init(reservationId: reservationId, offerId: offerId, signature: signature)
        }
    }
    struct Current {
        let packageName, status, gateway: String
        let periodEnd, trialEnd: Date?
        let cancelAtPeriodEnd: Bool
    }

    enum Period: Hashable { case monthly, yearly }

    @EnvironmentObject private var store: StoreService
    @State private var packages: [Package] = []
    @State private var period: Period = .monthly
    @State private var current: Current?
    @State private var loading = true
    @State private var error: String?
    @State private var showManage = false
    @State private var legalDoc: String?

    // Coupon
    @State private var preferredPackageId: String?
    @State private var couponCode: String
    @State private var couponPackageId: String?
    @State private var coupon: Coupon?
    @State private var couponBusy = false
    @State private var couponError: String?
    @State private var showOfferCode = false
    /// J4: required before any purchase (express request + loss of the 14-day withdrawal right).
    @State private var waiverAccepted = false
    /// A code from a push / promo CTA or a link is validated right away (once).
    @State private var autoRedeem: Bool

    /// `initialPackageId` / `initialCode` come from a deep link, a news push or a promo CTA.
    init(initialPackageId: String? = nil, initialCode: String? = nil) {
        _preferredPackageId = State(initialValue: initialPackageId)
        _couponCode = State(initialValue: DeepLinks.cleanCode(initialCode) ?? "")
        _autoRedeem = State(initialValue: DeepLinks.cleanCode(initialCode) != nil)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Text("👑").font(.system(size: 44))
                    Text(T("sub_title_premium")).font(.title.bold()).foregroundStyle(Radar.text)
                    Text(T("sub_header_tagline")).font(.subheadline).foregroundStyle(Radar.textSec)
                }
                if let current { currentCard(current) }
                if let error { Text(error).foregroundStyle(Radar.trapSoft) }
                if loading { ProgressView().tint(Radar.accent) }
                if !loading && packages.isEmpty && error == nil {
                    Text(T("sub_no_packages")).foregroundStyle(Radar.textSec)
                }
                if hasPeriodToggle { periodToggle }
                if !buyable.isEmpty { couponCard }
                if !buyable.isEmpty { waiverCard }
                ForEach(shown) { packageCard($0) }

                Button(T("ios_restore_purchases")) { Task { await restore() } }
                    .buttonStyle(RadarOutlineButtonStyle())
                // App Store offer codes (created in App Store Connect) — Apple's own redemption sheet.
                Button(T("ios_redeem_app_store_code")) { showOfferCode = true }
                    .font(.footnote).foregroundStyle(Radar.accent)
                Button(T("ios_manage_subscription")) { showManage = true }
                    .font(.footnote).foregroundStyle(Radar.accent)

                // Auto-renewal disclosure + functional Terms / Privacy links (guideline 3.1.2).
                Text(T("ios_subscription_terms")).font(.caption2).foregroundStyle(Radar.textMuted)
                    .multilineTextAlignment(.center)
                HStack(spacing: 14) {
                    Button(T("legal_terms_of_use")) { legalDoc = LegalGate.docTerms }
                    Button(T("legal_privacy_policy")) { legalDoc = LegalGate.docPrivacy }
                    Button(T("legal_purchase_policy")) { legalDoc = LegalGate.docPurchase }
                }
                .font(.caption2).foregroundStyle(Radar.accent)
            }
            .padding(20)
            .frame(maxWidth: 720)              // iPad: readable column, centred
            .frame(maxWidth: .infinity)
        }
        .radarBackground()
        .navigationTitle(T("sub_title_premium"))
        .navigationBarTitleDisplayMode(.inline)
        .manageSubscriptionsSheet(isPresented: $showManage)
        .offerCodeRedemption(isPresented: $showOfferCode) { _ in
            // The redeemed transaction arrives through Transaction.updates (StoreService).
            Task { try? await Task.sleep(for: .seconds(2)); await load() }
        }
        .onDisappear { releaseCoupon() }
        .onChange(of: period) { _, _ in
            // The coupon belongs to one package; a package of the other period drops it (the code stays typed in).
            if let c = coupon, !shownBuyable.contains(where: { $0.id == c.packageId }) { releaseCoupon() }
            if !shownBuyable.contains(where: { $0.id == couponPackageId }) { couponPackageId = shownBuyable.first?.id }
        }
        .sheet(item: Binding(get: { legalDoc.map(IdentifiedDoc.init) }, set: { legalDoc = $0?.doc })) {
            LegalDocumentView(doc: $0.doc)
        }
        .task { await load() }
    }

    private func currentCard(_ c: Current) -> some View {
        RadarCard {
            VStack(alignment: .leading, spacing: 6) {
                Text(T("sub_current_plan")).font(.caption).foregroundStyle(Radar.textMuted)
                Text(c.packageName).font(.headline).foregroundStyle(Radar.text)
                Text(statusText(c)).font(.subheadline).foregroundStyle(Radar.safe)
                if let end = c.trialEnd ?? c.periodEnd {
                    Text((c.trialEnd != nil ? T("sub_trial_ends") : c.cancelAtPeriodEnd ? T("sub_access_until") : T("sub_renews"))
                         + ": " + end.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption).foregroundStyle(Radar.textSec)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func statusText(_ c: Current) -> String {
        switch c.status {
        case "trial", "trialing": return T("sub_status_trial")
        case "cancelled", "canceled": return T("sub_status_cancelled")
        default: return T("sub_status_active")
        }
    }

    private func packageCard(_ p: Package) -> some View {
        let product = store.products[p.appStoreProductId]
        return RadarCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(p.name).font(.title3.bold()).foregroundStyle(Radar.text)
                    Spacer()
                    if let product {
                        VStack(alignment: .trailing) {
                            if let c = coupon, c.packageId == p.id {
                                Text(product.displayPrice).font(.caption).strikethrough()
                                    .foregroundStyle(Radar.textMuted)
                                Text(couponPrice(c, product)).font(.headline).foregroundStyle(Radar.gold)
                            } else {
                                Text(product.displayPrice).font(.headline).foregroundStyle(Radar.gold)
                            }
                            Text(perText(p.duration)).font(.caption2).foregroundStyle(Radar.textMuted)
                            if p.isYearly, let n = monthsFree(p) {
                                Text(T("ios_plan_months_free", n)).font(.caption2.bold()).foregroundStyle(Radar.safe)
                            }
                        }
                    }
                }
                if !p.description.isEmpty { Text(p.description).font(.subheadline).foregroundStyle(Radar.textSec) }
                HStack(spacing: 12) {
                    if p.bagKg > 0 { benefit("🎒", T("sub_benefit_bag"), "\(p.bagKg) kg") }
                    if p.dailyTraps > 0 { benefit("🪤", T("sub_benefit_traps_day"), "\(p.dailyTraps)") }
                    if p.radius > 0 { benefit("📡", T("sub_benefit_radius"), "\(p.radius) m") }
                    if p.speed > 0 { benefit("⚡", T("sub_benefit_speed"), "+\(p.speed)%") }
                }
                if p.appStoreProductId.isEmpty || product == nil {
                    Text(T("ios_not_on_app_store")).font(.caption).foregroundStyle(Radar.textMuted)
                } else {
                    let withCoupon = coupon?.packageId == p.id
                    Button(withCoupon ? T("coupon_buy")
                           : p.trialDays > 0 ? T("sub_start_trial", p.trialDays) : T("sub_get_package", p.name)) {
                        Task { await buy(p) }
                    }
                    .buttonStyle(RadarButtonStyle())
                    .disabled(store.purchasingProductId != nil || !waiverAccepted)
                }
            }
        }
    }

    /// J4: mandatory checkbox before the App Store sheet (45/2014. Korm. rendelet 29. § (1) m).
    private var waiverCard: some View {
        RadarCard {
            Toggle(isOn: $waiverAccepted) {
                Text(T("waiver_checkbox")).font(.footnote).foregroundStyle(Radar.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.switch)
            .tint(Radar.accent)
            if !waiverAccepted {
                Text(T("ios_withdrawal_waiver_required")).font(.caption).foregroundStyle(Radar.textMuted)
            }
        }
    }

    /// Packages that can actually be bought here (App Store product loaded).
    private var buyable: [Package] {
        packages.filter { !$0.appStoreProductId.isEmpty && store.products[$0.appStoreProductId] != nil }
    }

    /// The toggle only appears when both an annual and a shorter plan can be bought.
    private var hasPeriodToggle: Bool {
        buyable.contains(where: \.isYearly) && buyable.contains(where: { !$0.isYearly })
    }

    /// Package cards for the selected period (all packages when there is no toggle).
    private var shown: [Package] {
        guard hasPeriodToggle else { return packages }
        return packages.filter { $0.isYearly == (period == .yearly) }
    }

    private var shownBuyable: [Package] { buyable.filter { p in shown.contains { $0.id == p.id } } }

    private var periodToggle: some View {
        VStack(spacing: 6) {
            Picker(T("ios_plan_yearly"), selection: $period) {
                Text(T("ios_plan_monthly")).tag(Period.monthly)
                Text(T("ios_plan_yearly")).tag(Period.yearly)
            }
            .pickerStyle(.segmented)
            if let n = buyable.filter(\.isYearly).compactMap(monthsFree).max() {
                Text(T("ios_plan_months_free", n)).font(.caption.bold()).foregroundStyle(Radar.safe)
            }
        }
    }

    /// "≈ N months free" from the real App Store prices: 12 − yearly ÷ monthly of the same level,
    /// rounded; nil below 2 (or without a monthly pair), so nothing misleading is shown.
    private func monthsFree(_ yearly: Package) -> Int? {
        guard let y = store.products[yearly.appStoreProductId]?.price else { return nil }
        let sameLevel = { (p: Package) -> Bool in
            !yearly.levelId.isEmpty ? p.levelId == yearly.levelId
                : !yearly.levelName.isEmpty && p.levelName == yearly.levelName
        }
        guard let monthly = buyable.first(where: { $0.duration == "1m" && sameLevel($0) }),
              let m = store.products[monthly.appStoreProductId]?.price, m > 0 else { return nil }
        let ratio = NSDecimalNumber(decimal: y / m).doubleValue
        let n = Int((12 - ratio).rounded())
        return n >= 2 && n < 12 ? n : nil
    }

    private var couponCard: some View {
        RadarCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(T("coupon_label")).font(.headline).foregroundStyle(Radar.text)
                if let c = coupon {
                    Text(T("coupon_applied", c.code, "−\(c.appliedPercent)%"))
                        .font(.subheadline.bold()).foregroundStyle(Radar.safe)
                    if let until = c.reservedUntil {
                        Text(T("coupon_reserved_until", until.formatted(date: .omitted, time: .shortened)))
                            .font(.caption).foregroundStyle(Radar.textSec)
                    }
                    Button(T("coupon_remove")) { releaseCoupon() }
                        .font(.footnote).foregroundStyle(Radar.accent)
                } else {
                    if shownBuyable.count > 1 {
                        Picker(T("coupon_label"), selection: Binding(
                            get: { couponPackageId ?? shownBuyable.first?.id ?? "" },
                            set: { couponPackageId = $0 })) {
                            ForEach(shownBuyable) { Text($0.name).tag($0.id) }
                        }
                        .pickerStyle(.segmented)
                    }
                    HStack(spacing: 10) {
                        TextField(T("coupon_label"), text: $couponCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit { Task { await redeem() } }
                            .radarField()
                        Button {
                            Task { await redeem() }
                        } label: {
                            if couponBusy { ProgressView().tint(Radar.onAccent) } else { Text(T("coupon_apply")) }
                        }
                        .buttonStyle(RadarButtonStyle())
                        .fixedSize()
                        .disabled(couponBusy || DeepLinks.cleanCode(couponCode) == nil)
                    }
                    if couponBusy {
                        Text(T("coupon_checking")).font(.caption).foregroundStyle(Radar.textMuted)
                    }
                }
                if let couponError {
                    Text(couponError).font(.caption).foregroundStyle(Radar.trapSoft)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Discounted price: the promotional offer's own App Store price when StoreKit knows it
    /// (that is what Apple charges), else the server's reserved price.
    private func couponPrice(_ c: Coupon, _ product: Product) -> String {
        if let offer = product.subscription?.promotionalOffers.first(where: { $0.id == c.offerId }) {
            return offer.displayPrice
        }
        if let minor = c.priceAfter, !c.currency.isEmpty {
            return (Decimal(minor) / 100).formatted(.currency(code: c.currency).locale(L10n.shared.locale))
        }
        return product.displayPrice
    }

    private func benefit(_ icon: String, _ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(icon)
            Text(value).font(.caption.bold()).foregroundStyle(Radar.text)
            Text(label).font(.caption2).foregroundStyle(Radar.textMuted)
        }
    }

    private func perText(_ duration: String) -> String {
        switch duration {
        case "1d": return T("sub_per_day")
        case "1w", "7d": return T("sub_per_week")
        case "3m": return T("sub_per_3_months")
        case "6m": return T("sub_per_6_months")
        case "1y", "12m": return T("sub_per_year")
        default: return T("sub_per_month")
        }
    }

    // MARK: Actions

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            async let pk = Backend.call(.getAvailablePackages)
            async let sub = Backend.call(.getMySubscription)
            packages = try await pk.list("packages").map(Package.init)
            if let s = try? await sub.map("subscription") {
                current = Current(packageName: s.string("packageName"), status: s.string("status", "expired"),
                                  gateway: s.string("gateway"), periodEnd: s.date("currentPeriodEnd"),
                                  trialEnd: s.date("trialEnd"), cancelAtPeriodEnd: s.bool("cancelAtPeriodEnd"))
                if current?.status == "expired" { current = nil }
            }
            await store.loadProducts(packages.map(\.appStoreProductId))
            if let pref = buyable.first(where: { $0.id == preferredPackageId }), hasPeriodToggle {
                period = pref.isYearly ? .yearly : .monthly
            }
            if couponPackageId == nil || !shownBuyable.contains(where: { $0.id == couponPackageId }) {
                couponPackageId = shownBuyable.first(where: { $0.id == preferredPackageId })?.id ?? shownBuyable.first?.id
            }
            if autoRedeem && coupon == nil && !buyable.isEmpty {
                autoRedeem = false
                await redeem(auto: true)
            }
        } catch {
            self.error = T("sub_load_failed", ServerErrorText.of(error))
        }
    }

    private func buy(_ p: Package) async {
        guard waiverAccepted else {
            Toaster.shared.show(T("ios_withdrawal_waiver_required"), seconds: 4)
            return
        }
        let used = coupon?.packageId == p.id ? coupon : nil
        let waiver = StoreService.WithdrawalWaiver(at: Date(), locale: L10n.shared.localeTag)
        do {
            let outcome = try await store.purchase(productId: p.appStoreProductId, packageId: p.id,
                                                   coupon: used?.storeOffer, waiver: waiver)
            // StoreService settles (active / pending) or releases (cancelled) the reservation.
            if used != nil { coupon = nil }
            switch outcome {
            case .active: Toaster.shared.show(T("sub_now_active", p.name), seconds: 4); await load()
            case .pending: Toaster.shared.show(T("ios_purchase_pending"), seconds: 5)
            case .cancelled: break
            }
        } catch {
            if used != nil { coupon = nil }   // released by StoreService
            Toaster.shared.show(ServerErrorText.of(error), seconds: 5)
        }
    }

    /// Validates the typed code for the selected package. `auto` (a code from a push / link, e.g.
    /// `trapp://subscription?coupon=XMAS50` without a package): annual packages are tried first and
    /// a `wrong_package` answer moves on to the next package, so XMAS50 lands on the yearly plan.
    private func redeem(auto: Bool = false) async {
        guard let code = DeepLinks.cleanCode(couponCode) else { return }
        let selected = buyable.first(where: { $0.id == couponPackageId }) ?? shownBuyable.first ?? buyable.first
        var candidates: [Package]
        if auto && buyable.first(where: { $0.id == preferredPackageId }) == nil {
            candidates = buyable.filter(\.isYearly) + buyable.filter { !$0.isYearly }
        } else {
            candidates = selected.map { [$0] } ?? []
        }
        guard !candidates.isEmpty else { return }
        couponCode = code
        couponError = nil
        couponBusy = true
        defer { couponBusy = false }
        do {
            for (i, package) in candidates.enumerated() {
                let r = try await Backend.call(.validateCoupon, ["code": code, "packageId": package.id, "platform": "ios"])
                guard r.bool("ok") else {
                    // ok:false never leaves a reservation behind (backend §5).
                    if r.str("reason") == "wrong_package" && i < candidates.count - 1 { continue }
                    couponError = r.str("detail") == "ios_offer_signing_not_configured"
                        ? T("ios_coupon_offer_unavailable") : Self.reasonText(r.str("reason"))
                    return
                }
                let reservationId = r.string("reservationId")
                let storeInfo = r.map("store")
                // iOS needs a promotional offer in App Store Connect for the coupon's discount tier.
                guard let offerId = storeInfo?.str("iosOfferId"), !offerId.isEmpty else {
                    if !reservationId.isEmpty { Backend.fire(.releaseCouponReservation, ["reservationId": reservationId]) }
                    couponError = T("ios_coupon_offer_unavailable")
                    return
                }
                if hasPeriodToggle { period = package.isYearly ? .yearly : .monthly }
                couponPackageId = package.id
                coupon = Coupon(code: r.string("code", code), packageId: package.id, reservationId: reservationId,
                                offerId: offerId, currency: r.string("currency"),
                                appliedPercent: r.int("appliedPercent") ?? 0,
                                priceAfter: r.int("priceAfter"), reservedUntil: r.date("reservedUntil"),
                                signature: StoreService.OfferSignature(storeInfo?.map("iosSignature")))
                return
            }
        } catch {
            // resource-exhausted "rate_limited": 10 tries per minute.
            couponError = FunctionsFailure(error).code == .resourceExhausted
                ? T("error_too_many_attempts") : T("coupon_err_generic")
        }
    }

    /// Drops the coupon and frees the reserved price on the server.
    private func releaseCoupon() {
        guard let c = coupon else { return }
        coupon = nil
        StoreService.release(c.storeOffer)
    }

    /// validateCoupon reasons (coupons.ts) → the same texts as Android (strings_coupon.xml), except:
    /// App Store rule 3.1.1 / 3.1.3(b): nothing in the app may point to the website, so
    /// `no_store_offer` uses the iOS text (Android's mentions the website) and gift codes
    /// (`gift_code_web_only`) get a neutral "can't be used in the app".
    static func reasonText(_ reason: String?) -> String {
        let reason = reason ?? ""
        switch reason {
        case "not_found", "expired", "inactive", "used_up", "already_used", "wrong_package",
             "wrong_platform", "not_assigned_to_you":
            return T("coupon_err_\(reason)")
        case "no_store_offer": return T("ios_coupon_offer_unavailable")
        case "gift_code_web_only": return T("ios_coupon_not_in_app")
        case "rate_limited": return T("error_too_many_attempts")
        default:
            return T("coupon_err_generic")   // price_too_low, coupon_offer_without_coupon, anything new
        }
    }

    private func restore() async {
        do {
            if try await store.restore() {
                Toaster.shared.show(T("ios_purchase_active"), seconds: 4); await load()
            } else {
                Toaster.shared.show(T("ios_no_purchases_found"))
            }
        } catch {
            Toaster.shared.show(ServerErrorText.of(error), seconds: 5)
        }
    }
}
