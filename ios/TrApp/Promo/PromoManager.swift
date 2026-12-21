import Foundation
import UIKit
import Combine
import UserNotifications
import FirebaseAuth

/// In-game promos (docs/PUSH-TABLET-ORA-ARAK-2026-12-05.md §2/B; port of Android PromoManager).
///
/// - `getActivePromos()` on start, on return after ≥ 5 min and hourly; the server already filters
///   active / audience / window and adds the player's counters, totals and the global cooldown.
/// - Triggers: app_open (once per session, map ready), session_minutes n (play time in this
///   session), after_placement / after_disarm (every Nth in this session), placements_total /
///   disarms_total (one-time milestone, remembered per uid), after_capture.
/// - Selection: highest priority that matches the trigger, the window (server timeZone, daysOfWeek
///   1 = Monday, fromHour..<toHour, may wrap), the caps and — for the box only — the global cooldown.
/// - Box: never over a minigame / placement / overlay; it is queued and shown afterwards.
///   With both channels on, only the box (the app is in the foreground anyway).
/// - Notification channel: a local notification (type "promo"), blocked by newsPushOptOut.
/// - logPromoEvent impression BEFORE showing; `allowed:false` → not shown. Click / dismiss logged.
@MainActor
final class PromoManager: ObservableObject {
    static let shared = PromoManager()
    static let notificationType = "promo"

    struct Trigger { let type: String; let n: Int? }

    struct Promo: Identifiable, Equatable {
        let id: String
        let priority: Int
        let category, title, body, ctaLabel, imageUrl: String
        let ctaType, packageId, discountCode, url: String
        let box, notification: Bool
        let startAt, endAt: Int64?
        let daysOfWeek: Set<Int>?
        let fromHour, toHour: Int?
        let triggers: [Trigger]
        let perDay, total, minMinutesBetween: Int?
        /// A/B variant (getActivePromos → variantId, null for a plain promo); echoed in every logPromoEvent.
        let variantId: String?

        static func == (a: Promo, b: Promo) -> Bool { a.id == b.id }

        init?(_ m: [String: Any]) {
            guard let id = m.str("id"), !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let cta = m.map("cta") ?? [:], ch = m.map("channels") ?? [:]
            let w = m.map("window") ?? [:], caps = m.map("caps") ?? [:]
            self.id = id
            priority = m.int("priority") ?? 0
            category = m.string("category", "offer")
            title = m.string("title"); body = m.string("body")
            ctaLabel = m.string("ctaLabel"); imageUrl = m.string("imageUrl")
            ctaType = DeepLinks.clean(cta.str("type")) ?? DeepLinks.ctaNone
            packageId = cta.string("packageId"); discountCode = cta.string("discountCode"); url = cta.string("url")
            box = ch.bool("box"); notification = ch.bool("notification")
            startAt = w.int64("startAt") ?? w.int64("startAtMs")
            endAt = w.int64("endAt") ?? w.int64("endAtMs")
            let days = (w["daysOfWeek"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? []
            daysOfWeek = days.isEmpty ? nil : Set(days)
            fromHour = w.int("fromHour"); toHour = w.int("toHour")
            triggers = m.list("triggers").compactMap { t in t.str("type").map { Trigger(type: $0, n: t.int("n")) } }
            perDay = caps.int("perDay"); total = caps.int("total"); minMinutesBetween = caps.int("minMinutesBetween")
            variantId = m.str("variantId").flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    private struct Counter { var shownToday: Int; var dayKey: String; var shownTotal: Int; var lastShownAt: Int64? }

    /// The promo box on screen (nil = none).
    @Published private(set) var box: Promo?

    // Server state
    private var promos: [Promo] = []
    private var counters: [String: Counter] = [:]
    private var loaded = false
    private var fetching = false
    private var lastFetch: Date?
    private var lastFetchAttempt: Date?
    private var clockOffsetMs: Int64 = 0
    private var serverPlacementsTotal = 0
    private var serverDisarmsTotal = 0
    private var localPlacements = 0
    private var localDisarms = 0
    private var globalCooldownMinutes = 10
    private var lastBoxShownAt: Int64?
    private var timeZone = TimeZone.current
    /// users.newsPushOptOut — blocks only the notification channel.
    var notificationsOptedOut = false

    // Session
    private var sessionPlay: TimeInterval = 0
    private var resumedAt: Date?
    private var pausedAt: Date?
    private var sessionPlacements = 0
    private var sessionDisarms = 0
    private var sessionCaptures = 0
    private var firedSessionMinutes = Set<String>()
    private var appOpenPending = true

    // Display
    private var running = false
    private var appActive = true
    private var mapVisible = false
    private var busy = false
    private var inFlight = false
    private var queued: Promo?
    private var impressedWaiting: Promo?
    private var ticker: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var bag = Set<AnyCancellable>()

    private static let hardMinGapMs: Int64 = 10_000
    private static let resumeRefresh: TimeInterval = 5 * 60
    private static let hourlyRefresh: TimeInterval = 60 * 60
    private static let sessionGap: TimeInterval = 30 * 60

    private var resumed: Bool { running && appActive && mapVisible }

    // MARK: Lifecycle (MainTabView / GameMapView)

    func start(game: GameViewModel) {
        guard !running else { return }
        running = true
        appActive = UIApplication.shared.applicationState == .active
        startSession()
        // "Busy" = minigame / placement / full-screen overlay (Android setupPromoBox busyFlows).
        Publishers.CombineLatest4(
            game.$placementPhase.map { $0 != .idle },
            game.$placement.map { $0 != nil },
            game.disarm.$state.map { s -> Bool in
                switch s {
                case .revealing, .disarming, .capturedWhileDisarming, .complete: return true
                default: return false
                }
            },
            Publishers.CombineLatest4(game.$trapped.map { $0 != nil }, game.$reward.map { $0 != nil },
                                      game.$victory.map { $0 != nil },
                                      game.$sceneEvent.map { $0 != nil }).map { $0 || $1 || $2 || $3 }
        )
        .map { $0 || $1 || $2 || $3 }
        .removeDuplicates()
        .sink { [weak self] in self?.setBusy($0) }
        .store(in: &bag)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.setAppActive(true) }.store(in: &bag)
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.setAppActive(false) }.store(in: &bag)
        // The map may have appeared before start() (onAppear order): resume right away then.
        if resumed { onResume() } else { refresh() }
    }

    func stop() {
        running = false
        bag.removeAll()
        ticker?.cancel(); ticker = nil
        idleTask?.cancel(); idleTask = nil
        promos = []; counters = [:]; loaded = false; box = nil; queued = nil; impressedWaiting = nil
        lastBoxShownAt = nil
    }

    /// The map tab is on screen (boxes only appear over the map).
    func setMapVisible(_ visible: Bool) {
        guard mapVisible != visible else { return }
        mapVisible = visible
        visible ? onResume() : onPause()
        if visible, appOpenPending { fireAppOpenIfReady() }
    }

    private func setAppActive(_ active: Bool) {
        guard appActive != active else { return }
        appActive = active
        active ? onResume() : onPause()
    }

    private func onResume() {
        guard resumed else { return }
        let now = Date()
        if let p = pausedAt, now.timeIntervalSince(p) >= Self.sessionGap { startSession() }
        pausedAt = nil
        resumedAt = now
        if !loaded || lastFetchAttempt.map({ now.timeIntervalSince($0) >= Self.resumeRefresh }) ?? true { refresh() }
        startTicker()
        fireAppOpenIfReady()
        scheduleIdleShow(0)
    }

    private func onPause() {
        if let r = resumedAt { sessionPlay += Date().timeIntervalSince(r) }
        resumedAt = nil
        pausedAt = Date()
        ticker?.cancel(); ticker = nil
    }

    private func setBusy(_ value: Bool) {
        guard busy != value else { return }
        busy = value
        if !value { scheduleIdleShow(0.7) }
    }

    // MARK: Game events

    func onPlacementSuccess() {
        sessionPlacements += 1
        let before = serverPlacementsTotal + localPlacements
        localPlacements += 1
        let crossed = recordMilestones("placements_total", before: before, after: before + 1)
        trigger { p in
            p.triggers.contains { t in
                (t.type == "after_placement" && self.sessionPlacements % Self.everyN(t) == 0)
                    || (t.type == "placements_total" && crossed.contains(Self.milestoneKey(p.id, t)))
            }
        }
    }

    func onDisarmSuccess() {
        sessionDisarms += 1
        let before = serverDisarmsTotal + localDisarms
        localDisarms += 1
        let crossed = recordMilestones("disarms_total", before: before, after: before + 1)
        trigger { p in
            p.triggers.contains { t in
                (t.type == "after_disarm" && self.sessionDisarms % Self.everyN(t) == 0)
                    || (t.type == "disarms_total" && crossed.contains(Self.milestoneKey(p.id, t)))
            }
        }
    }

    /// The player walked into a trap; the box waits until the "trapped" overlay is closed.
    func onCaptured() {
        sessionCaptures += 1
        trigger { p in p.triggers.contains { $0.type == "after_capture" && self.sessionCaptures % Self.everyN($0) == 0 } }
    }

    // MARK: Box actions

    func boxTapped(_ p: Promo) {
        log(p.id, "click", channel: "box", variantId: p.variantId)
        if box?.id == p.id { box = nil }
        DeepLinks.shared.openCta(type: p.ctaType, packageId: p.packageId, code: p.discountCode, url: p.url)
        scheduleIdleShow(0.7)
    }

    /// × or the 12 s auto-hide.
    func boxDismissed(_ p: Promo) {
        guard box?.id == p.id else { return }
        log(p.id, "dismiss", channel: "box", variantId: p.variantId)
        box = nil
        scheduleIdleShow(0.7)
    }

    /// Tap on a promo local notification (PushService).
    func notificationTapped(_ info: [AnyHashable: Any]) {
        let s = { (k: String) in info[k] as? String }
        guard let id = s("promoId"), !id.isEmpty else { return }
        log(id, "click", channel: "notification", variantId: s("variantId"))
        DeepLinks.shared.openCta(type: s("ctaType"), packageId: s("packageId"), code: s("discountCode"), url: s("url"))
    }

    // MARK: Fetch

    private func refresh() {
        guard !fetching, Auth.auth().currentUser != nil else { return }
        fetching = true
        lastFetchAttempt = Date()
        Task {
            defer { fetching = false }
            guard let r = try? await Backend.call(.getActivePromos, nil) else { return }
            apply(r)
        }
    }

    private func apply(_ r: [String: Any]) {
        if let s = r.int64("serverTimeMs") { clockOffsetMs = s - Self.nowMs() }
        if let tz = r.str("timeZone").flatMap(TimeZone.init(identifier:)) { timeZone = tz }
        serverPlacementsTotal = r.int("placementsTotal") ?? 0
        serverDisarmsTotal = r.int("disarmsTotal") ?? 0
        localPlacements = 0; localDisarms = 0
        globalCooldownMinutes = r.int("globalCooldownMinutes") ?? 10
        lastBoxShownAt = Self.maxOpt(lastBoxShownAt, r.int64("lastPromoShownAt"))

        let today = dayKey(serverNow())
        var list: [Promo] = []
        for m in r.list("promos") {
            guard let p = Promo(m) else { continue }
            var c = Counter(shownToday: m.int("shownToday") ?? 0, dayKey: today,
                            shownTotal: m.int("shownTotal") ?? 0, lastShownAt: m.int64("lastShownAt"))
            // Never go below what we counted ourselves since the last fetch.
            if let prev = counters[p.id] {
                if prev.dayKey == today { c.shownToday = max(c.shownToday, prev.shownToday) }
                c.shownTotal = max(c.shownTotal, prev.shownTotal)
                c.lastShownAt = Self.maxOpt(c.lastShownAt, prev.lastShownAt)
            }
            counters[p.id] = c
            list.append(p)
        }
        promos = list.sorted { $0.priority > $1.priority }
        loaded = true
        lastFetch = Date()
        if let q = queued { queued = promos.first { $0.id == q.id } }
        fireAppOpenIfReady()
        scheduleIdleShow(0)
    }

    // MARK: Selection

    private func trigger(onChosen: (Promo) -> Void = { _ in }, _ matches: (Promo) -> Bool) {
        guard loaded else { return }
        let now = serverNow()
        let cooldownOk = globalCooldownOk(now)
        guard let chosen = promos.first(where: { p in
            guard matches(p), inWindow(p, now), capsOk(p, now) else { return false }
            if p.box { return cooldownOk }          // both channels on → box only
            return p.notification && !notificationsOptedOut
        }) else { return }
        onChosen(chosen)
        if chosen.box {
            if busy || !resumed || box != nil || inFlight || impressedWaiting != nil {
                if queued == nil || chosen.priority > (queued?.priority ?? .min) { queued = chosen }
                return
            }
            showBox(chosen)
        } else {
            postNotification(chosen)
        }
    }

    private func fireAppOpenIfReady() {
        guard appOpenPending, loaded, resumed else { return }
        appOpenPending = false
        trigger { p in p.triggers.contains { $0.type == "app_open" } }
    }

    private func checkSessionMinutes() {
        let minutes = Int(currentSessionPlay() / 60)
        guard minutes > 0 else { return }
        trigger(onChosen: { p in
            // Once per promo per session (the chosen one; the others stay eligible for a later tick).
            for t in p.triggers where t.type == "session_minutes" {
                if let n = t.n, minutes >= n { self.firedSessionMinutes.insert("\(p.id):\(n)") }
            }
        }) { p in
            p.triggers.contains { t in
                guard t.type == "session_minutes", let n = t.n else { return false }
                return minutes >= n && !self.firedSessionMinutes.contains("\(p.id):\(n)")
            }
        }
    }

    private func inWindow(_ p: Promo, _ now: Int64) -> Bool {
        if let s = p.startAt, now < s { return false }
        if let e = p.endAt, now >= e { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let date = Date(timeIntervalSince1970: TimeInterval(now) / 1000)
        let hour = cal.component(.hour, from: date)
        var dayDate = date
        if let from = p.fromHour, let to = p.toHour, from != to, !(from == 0 && to >= 24) {
            let inside = from < to ? (hour >= from && hour < to) : (hour >= from || hour < to)
            if !inside { return false }
            // Wrapping window (e.g. 22–2): the part after midnight belongs to the previous day.
            if from > to && hour < to { dayDate = cal.date(byAdding: .day, value: -1, to: date) ?? date }
        }
        if let days = p.daysOfWeek {
            let iso = (cal.component(.weekday, from: dayDate) + 5) % 7 + 1   // 1 = Monday … 7 = Sunday
            if !days.contains(iso) { return false }
        }
        return true
    }

    private func capsOk(_ p: Promo, _ now: Int64) -> Bool {
        guard let c = counters[p.id] else { return true }
        let today = c.dayKey == dayKey(now) ? c.shownToday : 0
        if let d = p.perDay, today >= d { return false }
        if let t = p.total, c.shownTotal >= t { return false }
        if let last = c.lastShownAt {
            if now - last < Self.hardMinGapMs { return false }
            if let m = p.minMinutesBetween, now - last < Int64(m) * 60_000 { return false }
        }
        return true
    }

    private func globalCooldownOk(_ now: Int64) -> Bool {
        guard let last = lastBoxShownAt, globalCooldownMinutes > 0 else { return true }
        return now - last >= Int64(globalCooldownMinutes) * 60_000
    }

    // MARK: Show

    private func showBox(_ p: Promo) {
        inFlight = true
        Task {
            if await impression(p, channel: "box") {
                if busy || !resumed || box != nil { impressedWaiting = p } else { box = p }
            }
            inFlight = false
            scheduleIdleShow(0.7)
        }
    }

    private func postNotification(_ p: Promo) {
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            guard await impression(p, channel: "notification") else { return }
            let content = UNMutableNotificationContent()
            content.title = p.title
            content.body = p.body
            content.sound = .default
            content.threadIdentifier = "news"
            content.userInfo = ["type": Self.notificationType, "promoId": p.id, "ctaType": p.ctaType,
                                "packageId": p.packageId, "discountCode": p.discountCode, "url": p.url,
                                "variantId": p.variantId ?? ""]
            if let a = await Self.imageAttachment(p.imageUrl) { content.attachments = [a] }
            try? await center.add(UNNotificationRequest(identifier: "promo_\(p.id)", content: content, trigger: nil))
        }
    }

    /// Shows the waiting / queued box once nothing else owns the screen.
    private func scheduleIdleShow(_ delay: TimeInterval) {
        idleTask?.cancel()
        idleTask = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, !busy, resumed, box == nil, !inFlight else { return }
            if let w = impressedWaiting { impressedWaiting = nil; box = w; return }
            guard let q = queued else { return }
            queued = nil
            let now = serverNow()
            if inWindow(q, now), capsOk(q, now), globalCooldownOk(now) { showBox(q) }
        }
    }

    /// Server-side cap check + counting. true = the promo may be shown.
    private func impression(_ p: Promo, channel: String) async -> Bool {
        guard let r = try? await Backend.call(.logPromoEvent, Self.event(p.id, "impression", channel: channel, variantId: p.variantId))
        else { return false }
        let now = serverNow()
        var c = counters[p.id] ?? Counter(shownToday: 0, dayKey: dayKey(now), shownTotal: 0, lastShownAt: nil)
        defer { counters[p.id] = c }
        guard r.bool("allowed") else {
            // Mirror the server's "no" so the same promo is not asked for again right away.
            switch r.str("reason") ?? "" {
            case "per_day": c.shownToday = max(c.shownToday, p.perDay ?? .max); c.dayKey = dayKey(now)
            case "min_between", "too_soon": c.lastShownAt = now
            case "global_cooldown": lastBoxShownAt = now
            case "total", "not_found", "inactive", "audience", "window", "channel": promos.removeAll { $0.id == p.id }
            default: break
            }
            return false
        }
        c.shownToday = r.int("shownToday") ?? (c.shownToday + 1)
        c.dayKey = dayKey(now)
        c.shownTotal = r.int("shownTotal") ?? (c.shownTotal + 1)
        c.lastShownAt = r.int64("lastShownAt") ?? now
        if channel == "box" { lastBoxShownAt = Self.maxOpt(lastBoxShownAt, c.lastShownAt) }
        return true
    }

    private func log(_ promoId: String, _ event: String, channel: String, variantId: String?) {
        Backend.fire(.logPromoEvent, Self.event(promoId, event, channel: channel, variantId: variantId))
    }

    /// logPromoEvent({promoId, event, channel?, variantId?}): variantId only for A/B promos.
    private static func event(_ promoId: String, _ event: String, channel: String, variantId: String?) -> [String: Any] {
        var d: [String: Any] = ["promoId": promoId, "event": event, "channel": channel]
        if let variantId, !variantId.isEmpty { d["variantId"] = variantId }
        return d
    }

    // MARK: Session helpers

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, resumed else { continue }
                checkSessionMinutes()
                let now = Date()
                if loaded, lastFetch.map({ now.timeIntervalSince($0) >= Self.hourlyRefresh }) ?? true,
                   lastFetchAttempt.map({ now.timeIntervalSince($0) >= Self.resumeRefresh }) ?? true {
                    refresh()
                }
            }
        }
    }

    private func startSession() {
        sessionPlay = 0
        sessionPlacements = 0; sessionDisarms = 0; sessionCaptures = 0
        firedSessionMinutes = []
        queued = nil
        appOpenPending = true
    }

    private func currentSessionPlay() -> TimeInterval {
        sessionPlay + (resumedAt.map { Date().timeIntervalSince($0) } ?? 0)
    }

    /// One-time milestones crossed by this event, remembered per uid.
    private func recordMilestones(_ type: String, before: Int, after: Int) -> Set<String> {
        guard let uid = Auth.auth().currentUser?.uid else { return [] }
        let key = "promo_milestones_\(uid)"
        let done = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        var crossed = Set<String>()
        for p in promos {
            for t in p.triggers where t.type == type {
                guard let n = t.n, before < n, after >= n else { continue }
                let k = Self.milestoneKey(p.id, t)
                if !done.contains(k) { crossed.insert(k) }
            }
        }
        if !crossed.isEmpty { UserDefaults.standard.set(Array(done.union(crossed)), forKey: key) }
        return crossed
    }

    private static func milestoneKey(_ id: String, _ t: Trigger) -> String { "\(id):\(t.type):\(t.n ?? 0)" }
    private static func everyN(_ t: Trigger) -> Int { max(t.n ?? 1, 1) }
    private static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    private func serverNow() -> Int64 { Self.nowMs() + clockOffsetMs }
    private static func maxOpt(_ a: Int64?, _ b: Int64?) -> Int64? {
        guard let a else { return b }
        guard let b else { return a }
        return max(a, b)
    }

    private func dayKey(_ ms: Int64) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    /// Local notification picture (same as the push extension does for remote pushes).
    private static func imageAttachment(_ s: String) async -> UNNotificationAttachment? {
        guard let url = URL(string: s), url.scheme?.lowercased() == "https",
              let result = try? await URLSession.shared.download(from: url) else { return nil }
        let tmp = result.0, mime = result.1.mimeType ?? ""
        let ext = mime.contains("png") ? "png" : mime.contains("gif") ? "gif" : "jpg"
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        guard (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "image", url: dest, options: nil)
    }
}
