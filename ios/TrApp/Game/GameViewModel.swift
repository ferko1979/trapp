import Foundation
import CoreLocation
import Combine
import UIKit
import FirebaseAuth
import FirebaseFirestore
import FirebaseFunctions

/// Map screen state (port of the game parts of Android GameActivity + GameViewModel):
/// 2 Firestore listeners (own user doc, own traps) + the nearby active traps from the
/// `getNearbyTraps` callable (AJANDEKKOD-KARACSONY §3: on start, every 20 s while the map is
/// visible, and after moving more than 100 m; falls back to the old `traps` status listener while
/// the callable is not deployed), bag, location loop,
/// presence heartbeat, trap placement, home base, login rewards and push-queued events.
@MainActor
final class GameViewModel: ObservableObject {
    enum PlacementPhase: Equatable { case idle, choosing, placing }

    struct PlacementProgress: Equatable {
        let sessionId: String
        let total: Int
        let leaveSeconds: Int
        var elapsed = 0
        var outOfRadiusCountdown = -1
        var metersToClose = 0
        var waitingForServer = false
        var complete = false
    }

    // Profile (users/{uid})
    @Published private(set) var displayName = ""
    @Published private(set) var username: String?
    @Published private(set) var xp = 0
    @Published private(set) var levelName = ""
    @Published private(set) var membership = "free"
    /// Every stored safe place in order (12-07); the first `bag.safeCount` are active, the rest paused.
    @Published private(set) var homeBases: [HomeBase] = []

    // Map
    @Published private(set) var activeTraps: [MapTrap] = []
    @Published private(set) var myGhostTraps: [MapTrap] = []
    @Published private(set) var inSafeZone = false

    // Bag + placement
    @Published private(set) var bag = BagState()
    @Published var placementPhase: PlacementPhase = .idle
    @Published var selectedTrap: TrapInventoryItem?
    @Published var placementTarget: CLLocationCoordinate2D?
    @Published private(set) var placement: PlacementProgress?
    @Published var placementError: String?

    // Overlays
    @Published var trapped: TrappedEvent?
    @Published var victory: CaptureVictoryEvent?
    @Published var reward: RewardEvent?
    /// Stand-alone trap scene (placement done / "your trap was disarmed"), only when the trap type
    /// has a picture or clip for it (12-21); otherwise the old toast / nothing.
    @Published var sceneEvent: TrapSceneEvent?

    let location = LocationService()
    let disarm = DisarmViewModel()

    private let db = Firestore.firestore()
    private var listeners: [ListenerRegistration] = []
    private var myDocs: [QueryDocumentSnapshot] = []
    private var previousMembership: String?
    private var running = false
    private var heartbeat: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var placementLoop: Task<Void, Never>?
    private var placementOutOfRadius = 0
    private var placementServerDone = false
    private var lastSent: CLLocation?
    private var failures = 0
    private var throttledUntil: Date?
    private var locationInFlight = false
    private var firstFixHandled = false

    private var forwards: Set<AnyCancellable> = []

    // Nearby traps (getNearbyTraps)
    static let nearbyRadiusM = 1000
    static let nearbyPollSeconds = 20
    static let nearbyRefetchMeters: CLLocationDistance = 100
    private var nearby: [MapTrap] = []
    private var nearbyCenter: CLLocation?
    private var nearbyPoll: Task<Void, Never>?
    private var nearbyInFlight = false
    private var mapVisible = false
    private var inForeground = true
    // M7 (VEDELEM-ATNEZES-2026-12-06): the old worldwide `traps where status == active` fallback
    // listener is gone. Other players' traps come ONLY from getNearbyTraps; the client reads only its
    // own traps directly (ownerUid listener).

    init() {
        // Nested observable objects: re-render the map when the disarm state or location changes.
        disarm.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        location.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        // A push queued an event while the app is open (e.g. "trap_disarmed" in the foreground).
        NotificationCenter.default.publisher(for: PushService.eventQueuedNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.onPushEventQueued() } }
            .store(in: &forwards)
        // 12-21: placing / disarming takes 5–60 minutes. Without the PT3 switch iOS suspends the app when
        // the screen locks, so the screen stays on; with it the countdown goes on in the background.
        Publishers.CombineLatest3($placement, disarm.$state, OnboardingModel.shared.$backgroundHold)
            .map { (hold: Self.holdPhase($0, $1), background: $2) }
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] now in self?.holdChanged(now.hold, background: now.background) }
            .store(in: &forwards)
    }

    // MARK: Placing / disarming with a locked screen (PT3, 2026-12-22)

    private enum HoldPhase { case none, placing, placed, disarming, disarmed }
    private var hold = HoldPhase.none
    /// The location keeps the app running in the background for the current countdown.
    @Published private(set) var holdInBackground = false

    private static func holdPhase(_ p: PlacementProgress?, _ s: DisarmViewModel.State) -> HoldPhase {
        if let p, !p.complete { return .placing }
        switch s {
        case .revealing, .disarming: return .disarming
        case .complete where p == nil: return .disarmed
        default: return p == nil ? .none : .placed
        }
    }

    private func holdChanged(_ next: HoldPhase, background: Bool) {
        let before = hold
        hold = next
        let running = next == .placing || next == .disarming
        // Switched on only while the app is on the screen: that is what "When In Use" allows.
        if running, background, !holdInBackground, inForeground, location.isAuthorized {
            holdInBackground = true
            location.setBackground(true)
        } else if !running || !background, holdInBackground {
            holdInBackground = false
            location.setBackground(false)
            if !inForeground { location.stop() }
            if !running, UIApplication.shared.applicationState == .background {
                let done = before == .placing ? next == .placed : next == .disarmed
                PushService.shared.notifyHoldEnd(
                    titleKey: !done ? "hold_ended" : before == .placing ? "hold_done_place" : "hold_done_disarm")
            }
        }
        UIApplication.shared.isIdleTimerDisabled = running && !holdInBackground
    }

    private var uid: String? { Auth.auth().currentUser?.uid }
    private var lang: String { L10n.shared.apiLang }

    // MARK: Lifecycle

    func start() {
        guard !running, let uid else { return }
        running = true
        location.onUpdate = { [weak self] loc in self?.onLocation(loc) }
        disarm.onCollected = { [weak self] trapId in self?.removeNearby(trapId) }
        location.start()
        inForeground = true
        observe(uid: uid)
        updateNearbyPolling()
        loadBag()
        startHeartbeat()
        startTicker()
        claimLoginReward()
        Backend.fire(.syncMyEmailVerification)
        db.collection("users").document(uid).updateData(["timeZone": TimeZone.current.identifier]) { _ in }
        consumePushEvents()
    }

    func stop() {
        guard running else { return }
        running = false
        listeners.forEach { $0.remove() }; listeners = []
        nearbyPoll?.cancel(); nearbyPoll = nil
        nearbyCenter = nil
        if holdInBackground { holdInBackground = false; location.setBackground(false) }
        location.stop()
        heartbeat?.cancel(); ticker?.cancel()
        Backend.fire(.trackUserPresence, ["status": "offline"])
    }

    /// scenePhase: active ↔ background (foreground-only location, presence like Android onResume/onPause).
    func setForeground(_ active: Bool) {
        guard running else { return }
        inForeground = active
        updateNearbyPolling()
        if active {
            location.start(); startHeartbeat(); consumePushEvents()
            PushService.shared.clearHoldEnd()
            holdChanged(hold, background: OnboardingModel.shared.backgroundHold)
        } else {
            // PT3: a running countdown needs the location (and the running app) with a locked screen too;
            // holdChanged() stops it at the end.
            if !holdInBackground { location.stop() }
            heartbeat?.cancel()
            Backend.fire(.trackUserPresence, ["status": "offline"])
        }
    }

    // MARK: Listeners

    private func observe(uid: String) {
        listeners.append(db.collection("users").document(uid).addSnapshotListener { [weak self] snap, _ in
            guard let self, let d = snap?.data() else { return }
            Task { @MainActor in self.applyUser(d) }
        })
        listeners.append(db.collection("traps").whereField("ownerUid", isEqualTo: uid).addSnapshotListener { [weak self] snap, _ in
            guard let self, let snap else { return }
            Task { @MainActor in self.myDocs = snap.documents; self.rebuildTraps() }
        })
    }

    private func applyUser(_ d: [String: Any]) {
        displayName = d.string("displayName", T("default_display_name"))
        username = d.str("username")
        xp = d.int("xp") ?? 0
        levelName = d.string("levelName")
        homeBases = HomeBase.list(from: d)
        PromoManager.shared.notificationsOptedOut = d.bool("newsPushOptOut")
        let m = d.string("membership", "free")
        if let prev = previousMembership, prev != m {
            loadBag()   // mapMinZoom + allowances change with the membership
            if m == "free" { Toaster.shared.show(T("msg_membership_revoked"), seconds: 4) }
        }
        previousMembership = m
        membership = m
    }

    private func rebuildTraps() {
        let me = uid
        // My own active traps come live from the ownerUid listener (a freshly placed trap shows
        // at once); the others from the last getNearbyTraps answer.
        let mineActive: [MapTrap] = myDocs.compactMap { doc in
            let d = doc.data()
            guard d.str("status") == "active", let lat = d.double("lat"), let lng = d.double("lng") else { return nil }
            return MapTrap(id: doc.documentID, coordinate: .init(latitude: lat, longitude: lng), ownerUid: me,
                           trapTypeId: d.string("trapTypeId"), status: "active", isMine: true, decoy: d.bool("decoy"))
        }
        let mineIds = Set(mineActive.map(\.id))
        let myAll = Set(myDocs.map(\.documentID))
        // A nearby "isMine" trap that my listener knows as non-active is a ghost, not an active marker.
        activeTraps = mineActive + nearby.filter { !mineIds.contains($0.id) && !($0.isMine && myAll.contains($0.id)) }
        let activeIds = Set(activeTraps.map(\.id))
        myGhostTraps = myDocs.compactMap { doc in
            let d = doc.data()
            guard !activeIds.contains(doc.documentID), let lat = d.double("lat"), let lng = d.double("lng"),
                  let status = d.str("status"), status != "active" else { return nil }
            return MapTrap(id: doc.documentID, coordinate: .init(latitude: lat, longitude: lng), ownerUid: me,
                           trapTypeId: d.string("trapTypeId"), status: status, isMine: true, decoy: d.bool("decoy"))
        }
    }

    // MARK: Nearby traps (getNearbyTraps)

    /// GameMapView onAppear / onDisappear: poll only while the map is on screen.
    func setMapVisible(_ visible: Bool) {
        mapVisible = visible
        updateNearbyPolling()
    }

    private func updateNearbyPolling() {
        let want = running && mapVisible && inForeground
        if !want { nearbyPoll?.cancel(); nearbyPoll = nil; return }
        guard nearbyPoll == nil else { return }
        nearbyPoll = Task { [weak self] in
            while !Task.isCancelled {
                guard let model = self else { return }
                await model.refreshNearby()
                try? await Task.sleep(for: .seconds(GameViewModel.nearbyPollSeconds))
            }
        }
    }

    private func refreshNearby() async {
        guard running, !nearbyInFlight, let loc = location.location else { return }
        nearbyInFlight = true
        defer { nearbyInFlight = false }
        do {
            let r = try await Backend.call(.getNearbyTraps, ["lat": loc.coordinate.latitude, "lng": loc.coordinate.longitude,
                                                             "radiusM": Self.nearbyRadiusM])
            let me = uid
            nearby = r.list("traps").compactMap { t in
                guard let id = t.str("id"), let lat = t.double("lat"), let lng = t.double("lng") else { return nil }
                let mine = t.bool("isMine")   // the owner's uid is never sent
                return MapTrap(id: id, coordinate: .init(latitude: lat, longitude: lng), ownerUid: mine ? me : nil,
                               trapTypeId: t.string("trapTypeId"), status: "active", isMine: mine, decoy: t.bool("decoy"))
            }
            nearbyCenter = loc
            rebuildTraps()
        } catch {
            // Silent on purpose: keep the last list; the next tick / move retries. This includes
            // failed-precondition "location_rejected" (V6: centre too far from the stored position)
            // and an old backend without getNearbyTraps (then only my own traps are shown — M7).
        }
    }

    /// A disarmed trap disappears at once instead of waiting for the next poll.
    private func removeNearby(_ trapId: String) {
        nearby.removeAll { $0.id == trapId }
        rebuildTraps()
    }

    // MARK: Location loop

    private func onLocation(_ loc: CLLocation) {
        if mapVisible, inForeground,
           nearbyCenter.map({ loc.distance(from: $0) > Self.nearbyRefetchMeters }) ?? true {
            Task { await refreshNearby() }
        }
        if !firstFixHandled {
            firstFixHandled = true
            triggerFirstLoginTrapGen(loc.coordinate)
        }
        // 1. Distance throttle (Android: skip moves under 5.5 m)
        if let last = lastSent, loc.distance(from: last) < 5.5 { return }
        // 2. Back-off after repeated failures / App Check throttling (5 min)
        if let until = throttledUntil, Date() < until { return }
        guard !locationInFlight, uid != nil else { return }
        locationInFlight = true

        // No direct player_locations write (the rules forbid it): the server stores the position
        // from updatePlayerLocation only.
        var payload: [String: Any] = ["lat": loc.coordinate.latitude, "lng": loc.coordinate.longitude]
        if loc.horizontalAccuracy >= 0 { payload["accuracy"] = loc.horizontalAccuracy }
        if loc.sourceInformation?.isSimulatedBySoftware == true { payload["mock"] = true }
        let body = payload

        Task {
            defer { locationInFlight = false }
            do {
                let data = try await Backend.call(.updatePlayerLocation, body)
                failures = 0; throttledUntil = nil; lastSent = loc
                DailyQuestsModel.shared.onResponse(data)
                if data.bool("captured") {
                    showTrapped(TrappedEvent(data))
                    UserDefaults.standard.removeObject(forKey: PushService.pendingTrappedKey)
                    return
                }
                let safe = data.bool("inSafeZone")
                if safe && !inSafeZone { Toaster.shared.show(T("msg_in_safe_zone"), seconds: 3) }
                inSafeZone = safe
                if safe { return }
                disarm.onLocationResponse(data)
            } catch {
                let f = FunctionsFailure(error)
                if f.code == .failedPrecondition, f.message.contains("location_rejected") {
                    // V6: an implausible jump was refused. Silent: no message, no growing back-off;
                    // the next fix is sent normally (lastSent stays the last accepted one).
                    throttledUntil = Date().addingTimeInterval(5)
                    return
                }
                failures = min(failures + 1, 8)
                let backoff = min(pow(2, Double(failures - 1)), 300)
                let tooMany = f.message.range(of: "Too many attempts", options: .caseInsensitive) != nil
                if tooMany || failures >= 8 {
                    throttledUntil = Date().addingTimeInterval(300)
                } else {
                    throttledUntil = Date().addingTimeInterval(backoff)
                }
            }
        }
    }

    private func triggerFirstLoginTrapGen(_ c: CLLocationCoordinate2D) {
        guard let uid else { return }
        let key = "first_login_trap_gen_done_\(uid)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        Task {
            if (try? await Backend.call(.triggerFirstLoginTrapGen, ["lat": c.latitude, "lng": c.longitude])) != nil {
                UserDefaults.standard.set(true, forKey: key)   // the backend is idempotent; retry next session on failure
            }
        }
    }

    // MARK: Presence + 1 s ticker

    private func startHeartbeat() {
        heartbeat?.cancel()
        Backend.fire(.trackUserPresence, ["status": "online"])
        heartbeat = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(180))
                if Task.isCancelled { break }
                Backend.fire(.trackUserPresence, ["status": "heartbeat"])
            }
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                tickRefill()
            }
        }
    }

    /// Client-side refill countdown; server re-sync every 5 minutes (Android tickRefillCountdowns).
    private func tickRefill() {
        updateStop()
        if let last = bag.lastSync, Date().timeIntervalSince(last) >= 300 { loadBag(); return }
        for i in bag.items.indices {
            if let s = bag.items[i].secondsUntilNextRefill, s > 0 { bag.items[i].secondsUntilNextRefill = s - 1 }
        }
        if let s = bag.decoy?.item.secondsUntilNextRefill, s > 0 { bag.decoy?.item.secondsUntilNextRefill = s - 1 }
    }

    /// 12-23: seconds of the enforced stop after a capture; 0 = traps may be placed. Counts down every second,
    /// so the bag unlocks by itself at the end.
    @Published private(set) var stopSecondsLeft = 0

    private func updateStop() {
        let left = CaptureStop.secondsLeft(bag.placementBlockedUntil)
        if left != stopSecondsLeft { stopSecondsLeft = left }
    }

    private func setPlacementBlocked(until: Date) {
        bag.placementBlockedUntil = until
        updateStop()
    }

    // MARK: Bag

    private var bagTask: Task<Void, Never>?
    private var bagReloadPending = false

    func loadBag() {
        if bagTask != nil { bagReloadPending = true; return }
        bag.loading = true; bag.error = nil
        bagTask = Task {
            do {
                let d = try await Backend.call(.getMyTrapInventory, ["lang": lang, "decoy": true])
                let rows = d.list("items")
                TrapAssetStore.shared.ingest(rows)
                if let d = d.map("decoy") { TrapAssetStore.shared.ingest([d]) }
                bag = BagState(items: rows.map(TrapInventoryItem.init),
                               currentWeight: d.double("currentBagWeight") ?? 0,
                               maxWeight: d.double("bagWeightCapacity") ?? 100,
                               mapMinZoom: d.double("mapMinZoom") ?? 10,
                               safeRadius: d.double("safePlaceRadiusMeters") ?? 500,
                               safeCount: d.int("safePlaceCount") ?? 1,
                               loading: false, error: nil, lastSync: Date(),
                               activity: TrapActivity(d.map("activity")),
                               decoy: DecoyBag(d.map("decoy")),
                               placementBlockedUntil: d.date("placementBlockedUntilEpochMs"))
                updateStop()
            } catch {
                bag.loading = false; bag.error = ServerErrorText.of(error)
            }
            bagTask = nil
            if bagReloadPending { bagReloadPending = false; loadBag() }
        }
    }

    // MARK: Placement (startTrapPlacement → 1 s tapTrapPlacement loop)

    func choose(_ item: TrapInventoryItem) {
        selectedTrap = item
        placementPhase = .choosing
        if placementTarget == nil, let here = location.location?.coordinate { placementTarget = here }
    }

    func cancelChoosing() { placementPhase = .idle; selectedTrap = nil; placementTarget = nil }

    func confirmPlacement() async {
        guard let trap = selectedTrap else { return }
        guard let target = placementTarget ?? location.location?.coordinate else {
            placementError = T("error_choose_location"); return
        }
        do {
            var body: [String: Any] = ["trapTypeId": trap.trapTypeId, "lat": target.latitude, "lng": target.longitude]
            if trap.decoy { body["decoy"] = true }
            let r = try await Backend.call(.startTrapPlacement, body)
            guard let sessionId = r.str("sessionId") else { throw NSError(domain: "TrApp", code: 0) }
            startPlacementProgress(sessionId: sessionId, total: r.int("requiredHoldSeconds") ?? 10,
                                   leave: r.int("placementLeaveSeconds") ?? 5)
        } catch {
            // 12-07 fair play: the server refuses a trap inside the player's own active home base.
            let f = FunctionsFailure(error)
            if f.reason == "safe_place_own_base" {
                placementError = T("web_home_err_own_base", fmtMeters(f.reasonValue ?? bag.safeRadius))
            } else if f.reason == "decoy_not_allowed" {
                placementError = T("decoy_not_allowed")
            } else if f.reason == CaptureStop.reason, let until = f.detailsMap.date("untilEpochMs") {
                setPlacementBlocked(until: until)
                placementError = CaptureStop.text(secondsLeft: CaptureStop.secondsLeft(until))
            } else {
                placementError = T("error_placement_failed", ServerErrorText.of(error))
            }
            if trap.decoy { loadBag() }   // the disguises may have changed
            placementPhase = .idle
        }
    }

    private func startPlacementProgress(sessionId: String, total: Int, leave: Int) {
        placementLoop?.cancel()
        placement = PlacementProgress(sessionId: sessionId, total: total, leaveSeconds: max(1, leave))
        placementPhase = .placing
        placementOutOfRadius = 0
        placementServerDone = false
        placementLoop = Task {
            var start = Date()
            var tick = 0
            while !Task.isCancelled {
                tick += 1
                let wait = start.addingTimeInterval(Double(tick)).timeIntervalSinceNow
                if wait > 0 {
                    try? await Task.sleep(for: .seconds(wait))
                } else if wait < -2 {
                    // The app was suspended (background / locked): go on from now instead of
                    // sending every missed second at once. Suspended time does not count.
                    start = Date().addingTimeInterval(-Double(tick - 1))
                    try? await Task.sleep(for: .seconds(1))
                }
                guard var p = placement, !Task.isCancelled else { break }
                p.elapsed = min(p.elapsed + 1, p.total); p.outOfRadiusCountdown = -1
                placement = p
                // Device-clock timer; the server sync runs alongside and never blocks the countdown.
                Task { await sendPlacementTap(sessionId) }
                if p.elapsed >= p.total { placement?.waitingForServer = true; break }
            }
            // The server counts only the taps that reached it. With 5–60 minute placements some get
            // lost on the network, so keep tapping until it confirms (Android awaitPlacementConfirmation).
            while !Task.isCancelled, placement?.sessionId == sessionId, !placementServerDone {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                await sendPlacementTap(sessionId)
            }
        }
    }

    /// One second of placement for the server. Answers of an older session are ignored.
    private func sendPlacementTap(_ sessionId: String) async {
        do {
            let r = try await Backend.call(.tapTrapPlacement, ["sessionId": sessionId, "incrementSeconds": 1])
            DailyQuestsModel.shared.onResponse(r)
            guard placement?.sessionId == sessionId else { return }
            placementOutOfRadius = 0
            if r.bool("completed") && !placementServerDone {
                placementServerDone = true
                placement?.elapsed = placement?.total ?? 0
                placement?.complete = true
                placementFinished()
            }
        } catch {
            guard placement?.sessionId == sessionId, !placementServerDone else { return }
            let f = FunctionsFailure(error)
            guard f.message.range(of: "closer", options: .caseInsensitive) != nil else {
                // Network hiccup: the next tap retries. A final refusal (empty bag, daily limit,
                // unknown session) ends the placement with the server's reason.
                if f.isTransient || LegalGate.isRequiredError(error) { return }
                cancelPlacement()
                placementError = T("error_placement_failed", ServerErrorText.of(error))
                return
            }
            placementOutOfRadius += 1
            let remaining = (placement?.leaveSeconds ?? 5) - placementOutOfRadius
            if remaining <= 0 { cancelPlacement(); placementError = T("error_placement_interrupted") }
            else {
                placement?.outOfRadiusCountdown = remaining
                placement?.metersToClose = Int(f.message.split(separator: ":").dropFirst().first ?? "") ?? 0
            }
        }
    }

    private func placementFinished() {
        OnboardingModel.shared.practicePlacementDone()
        let placed = selectedTrap
        placementLoop?.cancel(); placementLoop = nil
        placementPhase = .idle; selectedTrap = nil; placementTarget = nil
        // 12-21: the trap type's "placed" picture / clip when it has one, otherwise the old toast.
        if placed?.decoy == true {
            Toaster.shared.show(Decoys.emoji + " " + T("decoy_name") + " ✓")
        } else if let placed, TrapAssetStore.shared.scene(.placedOwner, for: placed.trapTypeId) != nil, sceneEvent == nil {
            sceneEvent = TrapSceneEvent(scene: .placedOwner, trapTypeId: placed.trapTypeId,
                                        title: T("msg_trap_placed"), subtitle: placed.name)
        } else {
            Toaster.shared.show(T("label_your_trap") + " ✓")
        }
        loadBag()
        // Promo triggers after_placement / placements_total (box waits until the flow is over).
        PromoManager.shared.onPlacementSuccess()
        Task { try? await Task.sleep(for: .seconds(1.5)); if placement?.complete == true { placement = nil } }
    }

    func cancelPlacement() {
        placementLoop?.cancel(); placementLoop = nil
        if let id = placement?.sessionId { Backend.fire(.cancelTrapPlacement, ["sessionId": id]) }
        placement = nil
        placementPhase = .idle; selectedTrap = nil; placementTarget = nil
    }

    // MARK: Home base

    /// Outcome of a home-base call, shown inside HomeBasesSheet (the root toast is hidden by the sheet).
    struct HomeBaseResult: Equatable { let ok: Bool; let text: String }

    /// Safe places with their state for the map and the list (index < bag.safeCount = active).
    var homeBaseZones: [HomeBaseZone] {
        let count = bag.safeCount
        return homeBases.enumerated().map { e in HomeBaseZone(base: e.element, index: e.offset, active: e.offset < count) }
    }

    /// There is room for one more active safe place in the player's plan.
    var canAddHomeBase: Bool { homeBases.count < bag.safeCount }

    /// Safe place at the current position (12-07): `placeId` moves that place here, nil adds a new
    /// one (`add: true`). The server only accepts it within 200 m of the last accepted position.
    func setHomeBase(placeId: String? = nil) async -> HomeBaseResult {
        guard let c = location.location?.coordinate else { return HomeBaseResult(ok: false, text: T("ios_location_denied")) }
        var body: [String: Any] = ["lat": c.latitude, "lng": c.longitude]
        if let placeId { body["placeId"] = placeId } else { body["add"] = true }
        do {
            let r = try await Backend.call(.setHomeBase, body)
            applyHomeBaseAnswer(r)
            return HomeBaseResult(ok: true, text: T("web_home_set_toast"))
        } catch {
            let f = FunctionsFailure(error)
            let v = f.reasonValue ?? 0
            let text: String
            switch f.reason {
            case "safe_place_limit"?: text = T("web_home_err_limit", Int(v))
            case "safe_place_overlap"?: text = T("web_home_err_overlap", fmtMeters(v))
            case "safe_place_rate"?: text = T("web_home_err_rate", Int(v))
            default: text = T("home_base_set_failed", ServerErrorText.of(error))
            }
            return HomeBaseResult(ok: false, text: text)
        }
    }

    func removeHomeBase(placeId: String) async -> HomeBaseResult {
        do {
            let r = try await Backend.call(.removeHomeBase, ["placeId": placeId])
            if r["homeBases"] != nil { homeBases = HomeBase.list(from: r) } else { homeBases.removeAll { $0.id == placeId } }
            inSafeZone = false   // the next updatePlayerLocation answer sets it again if another place covers us
            return HomeBaseResult(ok: true, text: T("home_base_removed"))
        } catch {
            return HomeBaseResult(ok: false, text: T("home_base_remove_failed", ServerErrorText.of(error)))
        }
    }

    /// setHomeBase answer `{ok, homeBases: [{id, lat, lng}], radiusMeters, safePlaceCount}`: show it at
    /// once instead of waiting for the users/{uid} listener.
    private func applyHomeBaseAnswer(_ r: [String: Any]) {
        if r["homeBases"] != nil { homeBases = HomeBase.list(from: r) }
        if let radius = r.double("radiusMeters") { bag.safeRadius = radius }
        if let count = r.int("safePlaceCount") { bag.safeCount = count }
    }

    // MARK: Events + rewards

    /// Android GameActivity: the first event wins and plays its sound (or the effect's default).
    func showTrapped(_ e: TrappedEvent) {
        if e.revengeExpiresAt != nil { Task { await RevengesModel.shared.refresh() } }
        if let until = e.placementBlockedUntil { setPlacementBlocked(until: until) }
        guard trapped == nil else { return }
        trapped = e
        Task { await TrapAssetStore.shared.ensureCatalog(for: e.trapTypeId) }   // caught_victim scene (12-21)
        PromoManager.shared.onCaptured()   // after_capture — shown once the overlay is closed
        SoundPlayer.shared.playTrapped(soundKey: e.soundKey, effectKind: e.effectKind)
    }

    private func consumePushEvents() {
        if let t = PushService.takePending(PushService.pendingTrappedKey) { showTrapped(TrappedEvent(t)) }
        if let v = PushService.takePending(PushService.pendingVictoryKey) {
            let event = CaptureVictoryEvent(v)
            victory = event
            Task { await TrapAssetStore.shared.ensureCatalog(for: event.trapTypeId) }   // caught_owner scene (12-21)
        }
        consumeDisarmedEvent()
    }

    /// PushService posted `eventQueuedNotification`: only the "your trap was disarmed" scene is taken
    /// right away (trapped / victory keep their old timing: map start + return to the foreground).
    private func onPushEventQueued() {
        guard running, inForeground else { return }
        consumeDisarmedEvent()
    }

    /// "trap_disarmed" push (now with `trapTypeId`): the owner sees the trap type's `disarmed_owner`
    /// scene. iOS had no in-app screen for this push, so without a picture nothing is shown (as before).
    private func consumeDisarmedEvent() {
        guard let e = PushService.takePending(PushService.pendingDisarmedKey) else { return }
        if e.bool("decoy") {   // PT6: my decoy worked
            guard sceneEvent == nil else { return }
            let points = e.int("points") ?? 0
            sceneEvent = TrapSceneEvent(scene: .disarmedOwner, trapTypeId: Decoys.type, title: T("decoy_worked_title"),
                                        subtitle: T("decoy_worked_body") + (points > 0 ? " +\(points) ⭐" : ""),
                                        fallbackEmoji: Decoys.emoji)
            return
        }
        let typeId = e.string("trapTypeId")
        guard !typeId.isEmpty else { return }
        Task {
            await TrapAssetStore.shared.ensureCatalog(for: typeId)
            guard TrapAssetStore.shared.scene(.disarmedOwner, for: typeId) != nil, sceneEvent == nil else { return }
            sceneEvent = TrapSceneEvent(scene: .disarmedOwner, trapTypeId: typeId, title: T("ios_scene_trap_disarmed_owner"))
        }
    }

    private func claimLoginReward() {
        Task {
            guard let d = try? await Backend.call(.claimLoginReward), !d.bool("alreadyClaimed") else { return }
            let awards = d.list("awardsGranted").map {
                RewardEvent.Award(iconEmoji: $0.string("iconEmoji", "🎁"), label: $0.string("label"),
                                  cards: $0.int("cardsGranted") ?? 0, xp: $0.int("xpGranted") ?? 0,
                                  bagRefill: $0.int("bagRefillGranted") ?? 0)
            }
            if !awards.isEmpty {
                reward = RewardEvent(streak: d.int("loginStreak") ?? 0, isDay1: d.bool("isDay1"), awards: awards)
                loadBag()
            }
        }
    }
}

/// "4:05" (minutes:seconds) for the 5–60 minute placing / disarming timers.
func clockText(_ seconds: Int) -> String {
    let s = max(0, seconds)
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// "1,5 km" / "500 m" in the app language (webapp `fmtMeters`). Top level = not main-actor isolated.
func fmtMeters(_ m: Double) -> String {
    guard m >= 1000 else { return "\(Int(m.rounded())) m" }
    let f = NumberFormatter()
    f.locale = L10n.shared.locale
    f.numberStyle = .decimal
    f.maximumFractionDigits = 1
    f.minimumFractionDigits = 0
    let km = f.string(from: NSNumber(value: m / 1000)) ?? String(format: "%.1f", m / 1000)
    return km + " km"
}
