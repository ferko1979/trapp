import Foundation
import CoreLocation
import Combine
import FirebaseAuth
import FirebaseFirestore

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
    @Published private(set) var homeBase: HomeBase?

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

    let location = LocationService()
    let disarm = DisarmViewModel()

    private let db = Firestore.firestore()
    private var listeners: [ListenerRegistration] = []
    private var activeDocs: [QueryDocumentSnapshot] = []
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
    /// true once the callable answered not-found / unimplemented (old backend): old status listener.
    private var legacyActiveListener = false
    private var activeListener: ListenerRegistration?

    init() {
        // Nested observable objects: re-render the map when the disarm state or location changes.
        disarm.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        location.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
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
        activeListener?.remove(); activeListener = nil
        nearbyPoll?.cancel(); nearbyPoll = nil
        nearbyCenter = nil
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
        } else {
            location.stop(); heartbeat?.cancel()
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
        if let hb = d.map("homeBase"), let lat = hb.double("lat"), let lng = hb.double("lng") {
            homeBase = HomeBase(coordinate: .init(latitude: lat, longitude: lng), radiusMeters: hb.double("radiusMeters") ?? 100)
        } else {
            homeBase = nil
        }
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
        if legacyActiveListener {
            activeTraps = activeDocs.compactMap { doc in
                let d = doc.data()
                guard let lat = d.double("lat"), let lng = d.double("lng") else { return nil }
                let owner = d.str("ownerUid")
                return MapTrap(id: doc.documentID, coordinate: .init(latitude: lat, longitude: lng), ownerUid: owner,
                               trapTypeId: d.string("trapTypeId"), status: "active", isMine: owner == me)
            }
        } else {
            // My own active traps come live from the ownerUid listener (a freshly placed trap shows
            // at once); the others from the last getNearbyTraps answer.
            let mineActive: [MapTrap] = myDocs.compactMap { doc in
                let d = doc.data()
                guard d.str("status") == "active", let lat = d.double("lat"), let lng = d.double("lng") else { return nil }
                return MapTrap(id: doc.documentID, coordinate: .init(latitude: lat, longitude: lng), ownerUid: me,
                               trapTypeId: d.string("trapTypeId"), status: "active", isMine: true)
            }
            let mineIds = Set(mineActive.map(\.id))
            let myAll = Set(myDocs.map(\.documentID))
            // A nearby "isMine" trap that my listener knows as non-active is a ghost, not an active marker.
            activeTraps = mineActive + nearby.filter { !mineIds.contains($0.id) && !($0.isMine && myAll.contains($0.id)) }
        }
        let activeIds = Set(activeTraps.map(\.id))
        myGhostTraps = myDocs.compactMap { doc in
            let d = doc.data()
            guard !activeIds.contains(doc.documentID), let lat = d.double("lat"), let lng = d.double("lng"),
                  let status = d.str("status"), status != "active" else { return nil }
            return MapTrap(id: doc.documentID, coordinate: .init(latitude: lat, longitude: lng), ownerUid: me,
                           trapTypeId: d.string("trapTypeId"), status: status, isMine: true)
        }
    }

    // MARK: Nearby traps (getNearbyTraps)

    /// GameMapView onAppear / onDisappear: poll only while the map is on screen.
    func setMapVisible(_ visible: Bool) {
        mapVisible = visible
        updateNearbyPolling()
    }

    private func updateNearbyPolling() {
        let want = running && mapVisible && inForeground && !legacyActiveListener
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
        guard running, !legacyActiveListener, !nearbyInFlight, let loc = location.location else { return }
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
                               trapTypeId: t.string("trapTypeId"), status: "active", isMine: mine)
            }
            nearbyCenter = loc
            rebuildTraps()
        } catch {
            switch FunctionsFailure(error).code {
            case .notFound, .unimplemented:
                startLegacyActiveListener()   // backend without getNearbyTraps yet
            default:
                break                          // keep the last list; next tick / move retries
            }
        }
    }

    /// Old behaviour (all active traps, direct read): only while getNearbyTraps is missing.
    private func startLegacyActiveListener() {
        guard !legacyActiveListener else { return }
        legacyActiveListener = true
        nearbyPoll?.cancel(); nearbyPoll = nil
        activeListener = db.collection("traps").whereField("status", isEqualTo: "active").addSnapshotListener { [weak self] snap, _ in
            guard let self, let snap else { return }
            Task { @MainActor in self.activeDocs = snap.documents; self.rebuildTraps() }
        }
    }

    /// A disarmed trap disappears at once instead of waiting for the next poll.
    private func removeNearby(_ trapId: String) {
        nearby.removeAll { $0.id == trapId }
        rebuildTraps()
    }

    // MARK: Location loop

    private func onLocation(_ loc: CLLocation) {
        if mapVisible, inForeground, !legacyActiveListener,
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
        guard !locationInFlight, let uid else { return }
        locationInFlight = true

        db.collection("player_locations").document(uid).setData([
            "lat": loc.coordinate.latitude, "lng": loc.coordinate.longitude, "updatedAt": FieldValue.serverTimestamp(),
        ]) { _ in }

        Task {
            defer { locationInFlight = false }
            do {
                let data = try await Backend.call(.updatePlayerLocation,
                                                  ["lat": loc.coordinate.latitude, "lng": loc.coordinate.longitude])
                failures = 0; throttledUntil = nil; lastSent = loc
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
                failures = min(failures + 1, 8)
                let backoff = min(pow(2, Double(failures - 1)), 300)
                let tooMany = FunctionsFailure(error).message.range(of: "Too many attempts", options: .caseInsensitive) != nil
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
        if let last = bag.lastSync, Date().timeIntervalSince(last) >= 300 { loadBag(); return }
        for i in bag.items.indices {
            if let s = bag.items[i].secondsUntilNextRefill, s > 0 { bag.items[i].secondsUntilNextRefill = s - 1 }
        }
    }

    // MARK: Bag

    private var bagTask: Task<Void, Never>?
    private var bagReloadPending = false

    func loadBag() {
        if bagTask != nil { bagReloadPending = true; return }
        bag.loading = true; bag.error = nil
        bagTask = Task {
            do {
                let d = try await Backend.call(.getMyTrapInventory, ["lang": lang])
                bag = BagState(items: d.list("items").map(TrapInventoryItem.init),
                               currentWeight: d.double("currentBagWeight") ?? 0,
                               maxWeight: d.double("bagWeightCapacity") ?? 100,
                               mapMinZoom: d.double("mapMinZoom") ?? 10,
                               loading: false, error: nil, lastSync: Date())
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
            let r = try await Backend.call(.startTrapPlacement, ["trapTypeId": trap.trapTypeId, "lat": target.latitude, "lng": target.longitude])
            guard let sessionId = r.str("sessionId") else { throw NSError(domain: "TrApp", code: 0) }
            startPlacementProgress(sessionId: sessionId, total: r.int("requiredHoldSeconds") ?? 10,
                                   leave: r.int("placementLeaveSeconds") ?? 5)
        } catch {
            placementError = T("error_placement_failed", ServerErrorText.of(error))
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
            let start = Date()
            var tick = 0
            while !Task.isCancelled {
                tick += 1
                let wait = start.addingTimeInterval(Double(tick)).timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard var p = placement, !Task.isCancelled else { break }
                p.elapsed = min(p.elapsed + 1, p.total); p.outOfRadiusCountdown = -1
                placement = p
                // Device-clock timer; the server sync runs alongside and never blocks the countdown.
                Task {
                    do {
                        let r = try await Backend.call(.tapTrapPlacement, ["sessionId": sessionId, "incrementSeconds": 1])
                        self.placementOutOfRadius = 0
                        if r.bool("completed") && !self.placementServerDone {
                            self.placementServerDone = true
                            placement?.elapsed = placement?.total ?? 0
                            placement?.complete = true
                            placementFinished()
                        }
                    } catch {
                        let msg = FunctionsFailure(error).message
                        guard msg.range(of: "closer", options: .caseInsensitive) != nil else { return }
                        self.placementOutOfRadius += 1
                        let remaining = (placement?.leaveSeconds ?? 5) - self.placementOutOfRadius
                        if remaining <= 0 { cancelPlacement(); placementError = T("error_placement_interrupted") }
                        else {
                            placement?.outOfRadiusCountdown = remaining
                            placement?.metersToClose = Int(msg.split(separator: ":").dropFirst().first ?? "") ?? 0
                        }
                    }
                }
                if p.elapsed >= p.total { placement?.waitingForServer = true; break }
            }
        }
    }

    private func placementFinished() {
        placementLoop?.cancel(); placementLoop = nil
        placementPhase = .idle; selectedTrap = nil; placementTarget = nil
        Toaster.shared.show(T("label_your_trap") + " ✓")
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

    func setHomeBase(_ c: CLLocationCoordinate2D) async {
        do {
            try await Backend.call(.setHomeBase, ["lat": c.latitude, "lng": c.longitude])
            Toaster.shared.show(T("home_base_set_toast"), seconds: 4)
        } catch {
            Toaster.shared.show(T("home_base_set_failed", ServerErrorText.of(error)), seconds: 4)
        }
    }

    func removeHomeBase() async {
        do {
            try await Backend.call(.removeHomeBase)
            homeBase = nil; inSafeZone = false
            Toaster.shared.show(T("home_base_removed"))
        } catch {
            Toaster.shared.show(T("home_base_remove_failed", ServerErrorText.of(error)), seconds: 4)
        }
    }

    // MARK: Events + rewards

    /// Android GameActivity: the first event wins and plays its sound (or the effect's default).
    func showTrapped(_ e: TrappedEvent) {
        guard trapped == nil else { return }
        trapped = e
        PromoManager.shared.onCaptured()   // after_capture — shown once the overlay is closed
        SoundPlayer.shared.playTrapped(soundKey: e.soundKey, effectKind: e.effectKind)
    }

    private func consumePushEvents() {
        if let t = PushService.takePending(PushService.pendingTrappedKey) { showTrapped(TrappedEvent(t)) }
        if let v = PushService.takePending(PushService.pendingVictoryKey) { victory = CaptureVictoryEvent(v) }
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
