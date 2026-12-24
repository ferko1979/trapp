import SwiftUI
import MapKit

/// The game map (Android GameActivity UI on MapKit): own position, traps (green = mine,
/// red = others, faded = my disarmed ones), home-base safe zones (all of them; paused = dashed purple),
/// danger rings of nearby traps,
/// trap placement by tapping the map, and the disarm / trapped / reward overlays.
struct GameMapView: View {
    @EnvironmentObject private var game: GameViewModel
    @ObservedObject private var intro = OnboardingModel.shared
    @ObservedObject private var quests = DailyQuestsModel.shared
    @ObservedObject private var revenges = RevengesModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var showBag = false
    @State private var showHomeBases = false
    @State private var showSafety = false
    @State private var showQuests = false
    @State private var showRevenges = false
    /// E1: the safety notice is shown once on the first map visit (then from the shield button).
    @AppStorage("safety_notice_seen_v1") private var safetySeen = false

    var body: some View {
        ZStack(alignment: .top) {
            map
            VStack(spacing: 8) {
                HudBar(game: game, location: game.location)
                QuestChip { showQuests = true }
                RevengeChip { showRevenges = true }
                if game.location.isDenied { LocationDeniedBanner() }
                Spacer()
                DisarmCard(disarm: game.disarm)
                // PT2: hidden while a countdown or the disarm card needs the space.
                if game.placement == nil, game.disarm.state == .idle { IntroBubble() }
                bottomBar
            }
            .padding(12)
            if let p = game.placement { PlacementProgressView(progress: p) { game.cancelPlacement() } }
            // 12-21: trap scene picture (placement done / "your trap was disarmed"), only with a picture.
            if let e = game.sceneEvent { TrapSceneOverlay(event: e) { game.sceneEvent = nil } }
            // In-game promo box (PromoManager): slides in at the top, waits while a minigame,
            // placement or overlay is up.
            PromoBoxHost()
        }
        .onAppear { PromoManager.shared.setMapVisible(true); game.setMapVisible(true) }
        .onDisappear { PromoManager.shared.setMapVisible(false); game.setMapVisible(false) }
        .sheet(isPresented: $showQuests) { DailyQuestsSheet() }
        .sheet(isPresented: $showRevenges) { RevengeSheet() }
        .sheet(isPresented: $showBag) { BagSheet().environmentObject(game) }
        .fullScreenCover(item: $game.trapped) { TrappedOverlay(event: $0) { game.trapped = nil } }
        .sheet(item: $game.victory, onDismiss: {
            // A capture is a win: count it, then maybe ask for a store rating (after the sheet is gone).
            RatingPrompt.shared.recordWin()
            RatingPrompt.shared.maybeAsk()
        }) { VictorySheet(event: $0) }
        .sheet(item: $game.reward) { RewardSheet(reward: $0) }
        .sheet(isPresented: $showSafety) { SafetyNoticeView(buttonTitle: T("action_close")) { showSafety = false } }
        // E1 + M8: first-run safety notice, then the location rationale before the system prompt.
        .sheet(isPresented: Binding(get: { !safetySeen || game.location.needsRationale }, set: { _ in })) {
            FirstRunSafetySheet(location: game.location, safetySeen: $safetySeen)
        }
        .sheet(isPresented: $showHomeBases) { HomeBasesSheet().environmentObject(game) }
        .alert(T("app_name"), isPresented: Binding(get: { game.placementError != nil }, set: { if !$0 { game.placementError = nil } })) {
            Button(T("action_close"), role: .cancel) {}
        } message: { Text(game.placementError ?? "") }
        .onChange(of: scenePhase) { _, phase in
            game.setForeground(phase == .active)
            if phase == .active { Task { await quests.loadIfNeeded() }; Task { await revenges.refresh() } }
        }
        .task(id: intro.enabled) { await intro.load() }
        .task(id: quests.enabled) { await quests.loadIfNeeded() }
        .task(id: revenges.enabled) { await revenges.refresh() }
    }

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                // 12-07: every safe place; the ones above the plan's count are paused (dashed purple, faint).
                ForEach(game.homeBaseZones) { z in
                    MapCircle(center: z.base.coordinate, radius: game.bag.safeRadius)
                        .foregroundStyle(z.active ? Radar.safe.opacity(0.15) : Color.purple.opacity(0.04))
                        .stroke(z.active ? Radar.safe : Color.purple.opacity(0.7),
                                style: StrokeStyle(lineWidth: 2, dash: z.active ? [] : [6, 6]))
                }
                ForEach(game.disarm.nearby) { t in
                    MapCircle(center: .init(latitude: t.lat, longitude: t.lng), radius: CLLocationDistance(t.radiusMeters))
                        .foregroundStyle(Radar.trap.opacity(0.18)).stroke(Radar.trap, lineWidth: 1.5)
                }
                ForEach(game.activeTraps) { t in
                    Annotation(t.decoy ? T("decoy_name") : t.isMine ? T("label_your_trap") : T("label_active_trap"), coordinate: t.coordinate) {
                        TrapPin(color: t.decoy ? Radar.gold : t.isMine ? Radar.safe : Radar.trap, emoji: t.decoy ? Decoys.emoji : "")
                    }
                    .annotationTitles(.hidden)
                }
                ForEach(game.myGhostTraps) { t in
                    Annotation(T(t.decoy ? "decoy_name" : "label_my_disassembled_trap"), coordinate: t.coordinate) {
                        TrapPin(color: .purple, emoji: t.decoy ? Decoys.emoji : "").opacity(0.5)
                    }
                    .annotationTitles(.hidden)
                }
                if game.placementPhase == .choosing, let target = game.placementTarget {
                    Marker(T("label_placement_target"), systemImage: "scope", coordinate: target).tint(Radar.gold)
                }
            }
            .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
            .mapControls { MapCompass(); MapScaleView() }
            .onTapGesture { point in
                guard game.placementPhase == .choosing, let c = proxy.convert(point, from: .local) else { return }
                game.placementTarget = c
            }
            .ignoresSafeArea(edges: .top)
        }
    }

    @ViewBuilder private var bottomBar: some View {
        if game.placementPhase == .choosing, let trap = game.selectedTrap {
            RadarCard {
                VStack(spacing: 10) {
                    Text(trap.decoy ? Decoys.emoji + "  " + T("decoy_as", trap.name) : "\(trap.displayEmoji)  \(trap.name)")
                        .font(.headline).foregroundStyle(Radar.text)
                    if trap.decoy { Text(T("decoy_only_you")).font(.footnote).foregroundStyle(Radar.gold) }
                    if game.stopSecondsLeft > 0 {
                        CaptureStopBanner(secondsLeft: game.stopSecondsLeft)
                    } else {
                        Text(T("error_choose_location")).font(.footnote).foregroundStyle(Radar.textSec)
                            .multilineTextAlignment(.center)
                    }
                    HStack {
                        Button(T("action_cancel_placement")) { game.cancelChoosing() }.buttonStyle(RadarOutlineButtonStyle())
                        Button(T("action_place_trap")) { Task { await game.confirmPlacement() } }.buttonStyle(RadarButtonStyle())
                            .disabled(game.stopSecondsLeft > 0)
                    }
                }
            }
        } else if game.placement == nil {
            HStack(spacing: 10) {
                Button { showHomeBases = true } label: { Image(systemName: "house.fill") }
                    .buttonStyle(RadarOutlineButtonStyle(color: Radar.safe)).frame(width: 64)
                    .accessibilityLabel(T("web_home_title"))
                Button { showBag = true } label: {
                    Label(T("bag_title"), systemImage: "bag.fill")
                }
                .buttonStyle(RadarButtonStyle())
                Button { showSafety = true } label: { Image(systemName: "exclamationmark.shield.fill") }
                    .buttonStyle(RadarOutlineButtonStyle(color: Radar.gold)).frame(width: 52)
                    .accessibilityLabel(T("safety_tips_title"))
                Button { withAnimation { camera = .userLocation(fallback: .automatic) } } label: {
                    Image(systemName: "location.fill")
                }
                .buttonStyle(RadarOutlineButtonStyle()).frame(width: 64)
                .accessibilityLabel(T("action_my_location"))
            }
        }
    }
}

private struct TrapPin: View {
    let color: Color
    /// PT6: 🎭 on my own decoys.
    var emoji = ""
    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.25)).frame(width: 30, height: 30)
            if !emoji.isEmpty { Text(emoji).font(.system(size: 18)) }
            else { Circle().fill(color).frame(width: 14, height: 14).overlay(Circle().stroke(.white, lineWidth: 2)) }
        }
    }
}

private struct HudBar: View {
    @ObservedObject var game: GameViewModel
    @ObservedObject var location: LocationService
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(game.displayName).font(.headline).foregroundStyle(Radar.text)
                Text("\(game.xp) \(T("label_xp"))" + (game.levelName.isEmpty ? "" : " · \(game.levelName)"))
                    .font(.caption).foregroundStyle(Radar.textSec)
            }
            Spacer()
            if game.inSafeZone { Text("🏠").accessibilityLabel(T("msg_in_safe_zone")) }
            Text(location.location.map { T("mh_gps_acc", Int($0.horizontalAccuracy.rounded())) } ?? T("mh_gps_wait"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(location.location == nil ? Radar.gold : Radar.safe)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Radar.surface.opacity(0.92), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct LocationDeniedBanner: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        RadarCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(T("ios_location_denied")).font(.subheadline).foregroundStyle(Radar.text)
                Button(T("ios_open_settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .font(.subheadline.bold()).foregroundStyle(Radar.accent)
            }
        }
    }
}

/// Bag (getMyTrapInventory): pick a trap to place.
struct BagSheet: View {
    @EnvironmentObject private var game: GameViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(T("bag_stats_format", Int(game.bag.currentWeight), Int(game.bag.maxWeight)))
                        .foregroundStyle(Radar.textSec)
                    ActiveDayRow(activity: game.bag.activity,
                                 anyPaused: game.bag.items.contains { $0.refillPaused })
                    if game.stopSecondsLeft > 0 { CaptureStopBanner(secondsLeft: game.stopSecondsLeft) }
                    if let e = game.bag.error { Text(e).foregroundStyle(Radar.trapSoft) }
                }
                Section(T("bag_section_traps")) {
                    if game.bag.loading && game.bag.items.isEmpty { ProgressView() }
                    if !game.bag.loading && game.bag.items.isEmpty { Text(T("ios_bag_empty")).foregroundStyle(Radar.textMuted) }
                    ForEach(game.bag.items) { item in
                        Button {
                            game.choose(item); dismiss()
                        } label: { BagRow(item: item) }
                        .disabled(item.bagCount <= 0 || game.stopSecondsLeft > 0)
                    }
                }
                if let decoy = game.bag.decoy {
                    DecoySection(decoy: decoy, traps: game.bag.items, blocked: game.stopSecondsLeft > 0) { game.choose($0); dismiss() }
                }
                Section { Text(T("bag_hint_select")).font(.footnote).foregroundStyle(Radar.textMuted) }
            }
            .navigationTitle(T("bag_title"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(T("action_close")) { dismiss() } } }
            .refreshable { game.loadBag() }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Safe places (home bases, 12-07): list with distance, "Move here", delete with confirmation,
/// paused marker; "+ New base where you are now" while the plan has room; upsell for free players.
/// Port of the webapp `HomeBasesModal` (webapp/src/screens/Game.tsx).
struct HomeBasesSheet: View {
    @EnvironmentObject private var game: GameViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var result: GameViewModel.HomeBaseResult?
    @State private var deleting: HomeBase?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(T("web_home_info", fmtMeters(game.bag.safeRadius), game.bag.safeCount))
                        .font(.subheadline).foregroundStyle(Radar.textSec)
                    if let result {
                        Text(result.text).font(.subheadline).foregroundStyle(result.ok ? Radar.safe : Radar.trapSoft)
                    }
                }
                Section {
                    ForEach(game.homeBaseZones) { z in row(z) }
                    if game.canAddHomeBase {
                        Button {
                            run { await game.setHomeBase() }
                        } label: {
                            Text(T("web_home_add")).font(.headline).foregroundStyle(Radar.accent)
                        }
                        .disabled(busy || game.location.location == nil)
                    }
                } footer: {
                    Text(T("web_home_here_hint"))
                }
                if game.homeBaseZones.contains(where: { !$0.active }) {
                    Section {
                        Label {
                            Text(T("web_legend_home_paused")).font(.footnote).foregroundStyle(Radar.textSec)
                        } icon: {
                            Image(systemName: "circle.dashed").foregroundStyle(Color.purple)
                        }
                    }
                }
                if game.membership == "free" {
                    Section {
                        Text(T("web_home_upsell")).font(.subheadline).foregroundStyle(Radar.text)
                        NavigationLink { SubscriptionView() } label: {
                            Label(T("web_home_upsell_btn"), systemImage: "crown.fill").foregroundStyle(Radar.gold)
                        }
                    }
                }
            }
            .navigationTitle(T("web_home_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(T("action_close")) { dismiss() } } }
            .refreshable { game.loadBag() }
            .alert(T("web_home_title"),
                   isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                   presenting: deleting) { base in
                Button(T("action_remove"), role: .destructive) {
                    let placeId = base.id
                    run { await game.removeHomeBase(placeId: placeId) }
                }
                Button(T("action_cancel"), role: .cancel) {}
            } message: { _ in
                Text(T("web_home_remove_q"))
            }
        }
        .presentationDetents([.medium, .large])
        // Fresh radius + active count (they depend on the level).
        .onAppear { game.loadBag() }
    }

    private func row(_ z: HomeBaseZone) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("🏠 " + T("web_home_row", z.index + 1)).font(.headline).foregroundStyle(Radar.text)
                if let d = distance(to: z.base) {
                    Text(T("web_home_dist", fmtMeters(d))).font(.caption).foregroundStyle(Radar.textSec)
                }
                if !z.active {
                    Text(T("web_home_paused")).font(.caption).foregroundStyle(Radar.gold)
                }
            }
            Spacer(minLength: 4)
            // Bordered styles keep the two buttons of a List row separately tappable.
            if z.active {
                Button(T("web_home_move")) {
                    let placeId = z.base.id
                    run { await game.setHomeBase(placeId: placeId) }
                }
                .buttonStyle(.bordered).tint(Radar.safe)
                .disabled(busy || game.location.location == nil)
            }
            Button(role: .destructive) { deleting = z.base } label: { Image(systemName: "trash") }
                .buttonStyle(.bordered).tint(Radar.trap)
                .disabled(busy)
                .accessibilityLabel(T("action_remove"))
        }
        .opacity(z.active ? 1 : 0.75)
    }

    private func distance(to base: HomeBase) -> Double? {
        guard let here = game.location.location else { return nil }
        return here.distance(from: CLLocation(latitude: base.coordinate.latitude, longitude: base.coordinate.longitude))
    }

    private func run(_ action: @escaping @MainActor () async -> GameViewModel.HomeBaseResult) {
        busy = true
        Task { @MainActor in
            let r = await action()
            result = r
            busy = false
        }
    }
}

/// 12-21 "active day": the bag refills only on days with ≥ 5 minutes of play. Paused → how many
/// minutes are still needed today; active → a small chip. Nothing when the server sent neither.
private struct ActiveDayRow: View {
    let activity: TrapActivity?
    let anyPaused: Bool

    var body: some View {
        if let a = activity, a.todayActive {
            Text(T("ios_activity_active_chip"))
                .font(.caption.bold())
                .foregroundStyle(Radar.safe)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Radar.safe.opacity(0.16), in: Capsule())
                .overlay(Capsule().stroke(Radar.safe.opacity(0.5), lineWidth: 1))
        } else if activity != nil || anyPaused {
            Label {
                Text(T("ios_activity_refill_hint", activity?.minutesLeft ?? 5))
                    .font(.footnote).foregroundStyle(Radar.gold)
            } icon: {
                Image(systemName: "hourglass").foregroundStyle(Radar.gold)
            }
        }
    }
}

struct BagRow: View {
    let item: TrapInventoryItem
    var body: some View {
        HStack(spacing: 12) {
            TrapIconView(iconUrl: item.iconUrl, emoji: item.displayEmoji, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.headline).foregroundStyle(Radar.text)
                if !item.description.isEmpty {
                    Text(item.description).font(.caption).foregroundStyle(Radar.textSec).lineLimit(2)
                }
                if item.refillPaused, item.bagCount < item.maxBagSlots {
                    Text("⏸ " + T("ios_bag_refill_paused")).font(.caption2).foregroundStyle(Radar.gold)
                } else if let s = item.secondsUntilNextRefill, s > 0, item.bagCount < item.maxBagSlots {
                    Text(T("bag_refill_in", Self.format(s))).font(.caption2).foregroundStyle(Radar.gold)
                }
            }
            Spacer()
            Text("\(item.bagCount)/\(item.maxBagSlots)").font(.subheadline.monospacedDigit()).foregroundStyle(Radar.accent)
        }
        .opacity(item.bagCount > 0 ? 1 : 0.5)
    }

    static func format(_ s: Int64) -> String {
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", Int(h), Int(m), Int(sec)) : String(format: "%d:%02d", Int(m), Int(sec))
    }
}

private struct PlacementProgressView: View {
    let progress: GameViewModel.PlacementProgress
    let onCancel: () -> Void
    var body: some View {
        VStack {
            Spacer()
            RadarCard {
                VStack(spacing: 10) {
                    Text(progress.waitingForServer ? T("label_confirming_placement") : T("label_placing_trap"))
                        .font(.headline).foregroundStyle(Radar.text)
                    ProgressView(value: Double(progress.elapsed), total: Double(max(progress.total, 1))).tint(Radar.gold)
                    Text("\(clockText(progress.elapsed)) / \(clockText(progress.total))").font(.caption.monospacedDigit()).foregroundStyle(Radar.textSec)
                    if progress.outOfRadiusCountdown >= 0 {
                        Text(T("ios_placement_move_back", progress.outOfRadiusCountdown))
                            .font(.footnote).foregroundStyle(Radar.trapSoft).multilineTextAlignment(.center)
                    }
                    if !progress.complete {
                        HoldLockHint()
                        Button(T("action_cancel_placement"), action: onCancel).buttonStyle(RadarOutlineButtonStyle(color: Radar.trap))
                    }
                }
            }
            .padding(12).padding(.bottom, 60)
        }
    }
}

/// Nearby trap → reveal → disarm → collected (DisarmViewModel states).
private struct DisarmCard: View {
    @ObservedObject var disarm: DisarmViewModel

    var body: some View {
        switch disarm.state {
        case .idle: EmptyView()
        case .nearby(let t):
            card {
                // M5: distances to another player's trap are shown rounded to 10 m.
                Text(T("notif_danger_title", roundedTen(t.distanceMeters))).font(.headline).foregroundStyle(Radar.trap)
                Text(T("alert_distance_danger", roundedTen(t.distanceMeters), t.radiusMeters)).font(.footnote).foregroundStyle(Radar.textSec)
                Text(T("alert_option_disassemble", t.disarmRadiusMeters, t.disarmLeaveSeconds))
                    .font(.caption).foregroundStyle(Radar.textMuted)
                HStack {
                    Button(T("action_dismiss")) { disarm.dismiss() }.buttonStyle(RadarOutlineButtonStyle())
                    Button(T("action_disassemble")) { disarm.startReveal(t) }.buttonStyle(RadarButtonStyle(color: Radar.gold, textColor: Radar.onGold))
                }
            }
        case .revealing(_, let p, let req, let tooFar, let countdown):
            card {
                Text(T("alert_revealing_title")).font(.headline).foregroundStyle(Radar.text)
                ProgressView(value: min(p, req), total: max(req, 1)).tint(Radar.accent)
                Text(T("alert_stay_still_revealing", Int(p), Int(req))).font(.footnote).foregroundStyle(Radar.textSec)
                if tooFar {
                    Text(T("error_too_far_to_disassemble") + " " + T("disarm_n_left", countdown ?? 0))
                        .font(.footnote).foregroundStyle(Radar.trapSoft)
                }
                Button(T("action_cancel")) { disarm.cancel() }.buttonStyle(RadarOutlineButtonStyle())
            }
        case .disarming(_, _, let p, let req, let meters, let countdown):
            card {
                Text(T("alert_disassembling_title")).font(.headline).foregroundStyle(Radar.text)
                ProgressView(value: min(p, req), total: max(req, 1)).tint(Radar.gold)
                Text(req >= 60 ? clockText(Int(req - p)) : T("label_disassemble_countdown", max(0, Int(req - p))))
                    .font(.footnote.monospacedDigit()).foregroundStyle(Radar.textSec)
                if let countdown {
                    Text(T("alert_disassembly_paused", meters) + " " + T("disarm_n_left", countdown))
                        .font(.footnote).foregroundStyle(Radar.trapSoft)
                }
                HoldLockHint()
                Button(T("action_cancel")) { disarm.cancel() }.buttonStyle(RadarOutlineButtonStyle())
            }
        case .capturedWhileDisarming(let t):
            card {
                Text(T("alert_trapped_title")).font(.headline).foregroundStyle(Radar.trap)
                Text(T("alert_entered_danger_zone", t.radiusMeters)).font(.footnote).foregroundStyle(Radar.textSec)
                Button(T("action_close")) { disarm.dismiss() }.buttonStyle(RadarButtonStyle())
            }
        case .complete(_, _, _, let decoy?):   // PT6: it was empty
            card {
                TrapSceneView(trapTypeId: Decoys.type, scene: .disarmedSelf, size: 160) {
                    Text(Decoys.emoji).font(.system(size: 88))
                }
                Text(T("decoy_empty_title")).font(.headline).foregroundStyle(Radar.gold)
                Text(T(decoy.own ? "decoy_own_back" : "decoy_empty_body")).foregroundStyle(Radar.text)
                    .multilineTextAlignment(.center)
                if decoy.points > 0 {
                    Text(T("pts_gained_toast", "\(decoy.points)")).font(.headline).foregroundStyle(Radar.gold)
                }
                Button(T("action_close")) { disarm.dismiss() }.buttonStyle(RadarButtonStyle(color: Radar.gold, textColor: Radar.onGold))
            }
        case .complete(let name, _, let trapTypeId, _):
            card {
                // 12-21: the trap type's "disarmed" picture / clip, nothing extra without one.
                TrapSceneView(trapTypeId: trapTypeId, scene: .disarmedSelf, size: 160) { EmptyView() }
                Text(T("alert_disassembled_title")).font(.headline).foregroundStyle(Radar.safe)
                Text(name).foregroundStyle(Radar.text)
                Button(T("reward_collect")) { disarm.dismiss() }.buttonStyle(RadarButtonStyle(color: Radar.safe))
            }
        case .error(let msg):
            card {
                Text(msg).font(.subheadline).foregroundStyle(Radar.trapSoft).multilineTextAlignment(.center)
                Button(T("action_close")) { disarm.dismiss() }.buttonStyle(RadarOutlineButtonStyle())
            }
        }
    }

    private func roundedTen(_ meters: Int) -> Int { max(10, Int((Double(meters) / 10).rounded()) * 10) }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        RadarCard { VStack(spacing: 10) { c() }.frame(maxWidth: .infinity) }
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Full-screen "You've been trapped!" (Android TrappedOverlayCompose).
private struct TrappedOverlay: View {
    let event: TrappedEvent
    let onClose: () -> Void
    @State private var report: SafetyTarget?
    @State private var block: SafetyTarget?

    /// J3: the trap's owner can be reported / blocked from here.
    private var owner: SafetyTarget? {
        guard !event.ownerUid.isEmpty else { return nil }
        return SafetyTarget(uid: event.ownerUid, username: event.ownerUsername,
                            context: ["trapId": event.trapId, "captureId": event.captureId])
    }

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            TrapSceneView(trapTypeId: event.trapTypeId, scene: .caughtVictim, size: event.revengeExpiresAt == nil ? 240 : 180) {
                Text(event.emoji.isEmpty ? "🪤" : event.emoji).font(.system(size: 96))
            }
            Text(T("label_trapped_title")).font(.largeTitle.weight(.black)).foregroundStyle(Radar.trap)
            if !event.ownerUsername.isEmpty {
                Text(T("label_caught_by", event.ownerUsername)).font(.headline).foregroundStyle(Radar.text)
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(effectText(now: context.date)).font(.subheadline).foregroundStyle(Radar.textSec).multilineTextAlignment(.center)
            }
            if let end = event.revengeExpiresAt, end > Date() { RevengeHint(expiresAt: end, gentle: event.revengeGentle, startsAt: event.revengeStartsAt) }
            Spacer()
            if let owner {
                HStack(spacing: 10) {
                    Button(T("safety_report")) { report = owner }
                        .buttonStyle(RadarOutlineButtonStyle(color: Radar.textSec))
                    Button(T("safety_block")) { block = owner }
                        .buttonStyle(RadarOutlineButtonStyle(color: Radar.trapSoft))
                }
            }
            Button(T("action_close"), action: onClose).buttonStyle(RadarButtonStyle(color: Radar.trap, textColor: .white))
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Radar.bg.ignoresSafeArea())
        .playerSafety(report: $report, block: $block)
    }

    private func effectText(now: Date) -> String {
        switch event.effectKind {
        case "timeout":
            // 12-23: "you can't place traps" only when the server really enforces it; otherwise as before.
            let left = CaptureStop.secondsLeft(event.placementBlockedUntil, now: now)
            return left > 0 ? T("trapped_no_place", durationText(left)) : T("trapped_frozen_for", durationText(Int(event.effectValue)))
        case "laughter": return T("label_trapped_effect_fun")
        default: return T("notif_title_captured")
        }
    }
}

private struct VictorySheet: View {
    let event: CaptureVictoryEvent
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var assets = TrapAssetStore.shared
    var body: some View {
        VStack(spacing: 16) {
            TrapSceneView(trapTypeId: event.trapTypeId, scene: .caughtOwner, size: 170) {
                Text(event.emoji.isEmpty ? "🎯" : event.emoji).font(.system(size: 72))
            }
            // M4 / V3: the name only comes for mutual friends; otherwise a neutral text.
            Text(event.capturedUsername.isEmpty ? T("safety_capture_neutral") : T("capture_caught_user", event.capturedUsername))
                .font(.title2.bold()).foregroundStyle(Radar.safe).multilineTextAlignment(.center)
            if event.revengeMultiplier > 1 { RevengeBadge(multiplier: event.revengeMultiplier, gentle: event.revengeGentle) }
            // PT8: only the trap goes on the card, never the caught player or the place.
            ShareButton(item: ShareItem(kind: .caught, emoji: event.emoji.isEmpty ? "🪤" : event.emoji,
                                        image: assets.assets(for: event.trapTypeId)?.icon,
                                        headline: T("share_caught"), message: T("share_msg_catch")))
            Button(T("action_close")) { dismiss() }.buttonStyle(RadarButtonStyle())
        }
        .padding(28)
        // Taller with a scene picture (12-21); the old one-emoji sheet keeps its medium height.
        .presentationDetents(assets.scene(.caughtOwner, for: event.trapTypeId) == nil ? [.medium] : [.large])
        .radarBackground()
    }
}

private struct RewardSheet: View {
    let reward: RewardEvent
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 14) {
            Text(reward.hourIndex.map { T("reward_hour_bonus", $0) } ?? T("reward_day_reward", max(reward.streak, 1)))
                .font(.title2.bold()).foregroundStyle(Radar.gold)
            ForEach(reward.awards, id: \.self) { a in
                HStack {
                    Text(a.iconEmoji).font(.title)
                    Text(a.label).foregroundStyle(Radar.text)
                    Spacer()
                    if a.xp > 0 { Text("+\(a.xp) \(T("label_xp"))").foregroundStyle(Radar.accent) }
                    if a.bagRefill > 0 { Text(T("reward_bag_refill", a.bagRefill)).foregroundStyle(Radar.accent) }
                }
            }
            Text(T(reward.isDay1 ? "reward_come_back_hourly" : "reward_keep_playing"))
                .font(.footnote).foregroundStyle(Radar.textSec).multilineTextAlignment(.center)
            Button(T("reward_collect")) { dismiss() }.buttonStyle(RadarButtonStyle(color: Radar.gold, textColor: Radar.onGold))
        }
        .padding(24)
        .presentationDetents([.medium])
        .radarBackground()
    }
}
