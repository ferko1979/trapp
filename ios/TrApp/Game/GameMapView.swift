import SwiftUI
import MapKit

/// The game map (Android GameActivity UI on MapKit): own position, traps (green = mine,
/// red = others, faded = my disarmed ones), home-base safe zone, danger rings of nearby traps,
/// trap placement by tapping the map, and the disarm / trapped / reward overlays.
struct GameMapView: View {
    @EnvironmentObject private var game: GameViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var showBag = false
    @State private var homeBaseDialog = false

    var body: some View {
        ZStack(alignment: .top) {
            map
            VStack(spacing: 8) {
                HudBar(game: game, location: game.location)
                if game.location.isDenied { LocationDeniedBanner() }
                Spacer()
                DisarmCard(disarm: game.disarm)
                bottomBar
            }
            .padding(12)
            if let p = game.placement { PlacementProgressView(progress: p) { game.cancelPlacement() } }
            // In-game promo box (PromoManager): slides in at the top, waits while a minigame,
            // placement or overlay is up.
            PromoBoxHost()
        }
        .onAppear { PromoManager.shared.setMapVisible(true); game.setMapVisible(true) }
        .onDisappear { PromoManager.shared.setMapVisible(false); game.setMapVisible(false) }
        .sheet(isPresented: $showBag) { BagSheet().environmentObject(game) }
        .fullScreenCover(item: $game.trapped) { TrappedOverlay(event: $0) { game.trapped = nil } }
        .sheet(item: $game.victory, onDismiss: {
            // A capture is a win: count it, then maybe ask for a store rating (after the sheet is gone).
            RatingPrompt.shared.recordWin()
            RatingPrompt.shared.maybeAsk()
        }) { VictorySheet(event: $0) }
        .sheet(item: $game.reward) { RewardSheet(reward: $0) }
        .alert(T("dialog_home_base_title"), isPresented: $homeBaseDialog) {
            Button(T("action_home_base_set")) {
                if let c = game.location.location?.coordinate { Task { await game.setHomeBase(c) } }
            }
            if game.homeBase != nil {
                Button(T("action_remove"), role: .destructive) { Task { await game.removeHomeBase() } }
            }
            Button(T("action_cancel"), role: .cancel) {}
        } message: {
            Text(T(game.homeBase == nil ? "dialog_home_base_set_new" : "dialog_home_base_move"))
        }
        .alert(T("app_name"), isPresented: Binding(get: { game.placementError != nil }, set: { if !$0 { game.placementError = nil } })) {
            Button(T("action_close"), role: .cancel) {}
        } message: { Text(game.placementError ?? "") }
        .onChange(of: scenePhase) { _, phase in game.setForeground(phase == .active) }
    }

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let hb = game.homeBase {
                    MapCircle(center: hb.coordinate, radius: hb.radiusMeters)
                        .foregroundStyle(Radar.safe.opacity(0.15)).stroke(Radar.safe, lineWidth: 2)
                }
                ForEach(game.disarm.nearby) { t in
                    MapCircle(center: .init(latitude: t.lat, longitude: t.lng), radius: CLLocationDistance(t.radiusMeters))
                        .foregroundStyle(Radar.trap.opacity(0.18)).stroke(Radar.trap, lineWidth: 1.5)
                }
                ForEach(game.activeTraps) { t in
                    Annotation(t.isMine ? T("label_your_trap") : T("label_active_trap"), coordinate: t.coordinate) {
                        TrapPin(color: t.isMine ? Radar.safe : Radar.trap)
                    }
                    .annotationTitles(.hidden)
                }
                ForEach(game.myGhostTraps) { t in
                    Annotation(T("label_my_disassembled_trap"), coordinate: t.coordinate) {
                        TrapPin(color: .purple).opacity(0.5)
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
                    Text("\(trap.displayEmoji)  \(trap.name)").font(.headline).foregroundStyle(Radar.text)
                    Text(T("error_choose_location")).font(.footnote).foregroundStyle(Radar.textSec)
                        .multilineTextAlignment(.center)
                    HStack {
                        Button(T("action_cancel_placement")) { game.cancelChoosing() }.buttonStyle(RadarOutlineButtonStyle())
                        Button(T("action_place_trap")) { Task { await game.confirmPlacement() } }.buttonStyle(RadarButtonStyle())
                    }
                }
            }
        } else if game.placement == nil {
            HStack(spacing: 10) {
                Button { homeBaseDialog = true } label: { Image(systemName: "house.fill") }
                    .buttonStyle(RadarOutlineButtonStyle(color: Radar.safe)).frame(width: 64)
                    .accessibilityLabel(T("dialog_home_base_title"))
                Button { showBag = true } label: {
                    Label(T("bag_title"), systemImage: "bag.fill")
                }
                .buttonStyle(RadarButtonStyle())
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
    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.25)).frame(width: 30, height: 30)
            Circle().fill(color).frame(width: 14, height: 14).overlay(Circle().stroke(.white, lineWidth: 2))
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
                    if let e = game.bag.error { Text(e).foregroundStyle(Radar.trapSoft) }
                }
                Section(T("bag_section_traps")) {
                    if game.bag.loading && game.bag.items.isEmpty { ProgressView() }
                    if !game.bag.loading && game.bag.items.isEmpty { Text(T("ios_bag_empty")).foregroundStyle(Radar.textMuted) }
                    ForEach(game.bag.items) { item in
                        Button {
                            game.choose(item); dismiss()
                        } label: { BagRow(item: item) }
                        .disabled(item.bagCount <= 0)
                    }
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

private struct BagRow: View {
    let item: TrapInventoryItem
    var body: some View {
        HStack(spacing: 12) {
            Text(item.displayEmoji).font(.system(size: 32))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.headline).foregroundStyle(Radar.text)
                if !item.description.isEmpty {
                    Text(item.description).font(.caption).foregroundStyle(Radar.textSec).lineLimit(2)
                }
                if let s = item.secondsUntilNextRefill, s > 0, item.bagCount < item.maxBagSlots {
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
                    Text("\(progress.elapsed) / \(progress.total) s").font(.caption.monospacedDigit()).foregroundStyle(Radar.textSec)
                    if progress.outOfRadiusCountdown >= 0 {
                        Text(T("ios_placement_move_back", progress.outOfRadiusCountdown))
                            .font(.footnote).foregroundStyle(Radar.trapSoft).multilineTextAlignment(.center)
                    }
                    if !progress.complete {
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
                Text(T("notif_danger_title", t.distanceMeters)).font(.headline).foregroundStyle(Radar.trap)
                Text(T("alert_distance_danger", t.distanceMeters, t.radiusMeters)).font(.footnote).foregroundStyle(Radar.textSec)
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
                Text(T("label_disassemble_countdown", max(0, Int(req - p)))).font(.footnote).foregroundStyle(Radar.textSec)
                if let countdown {
                    Text(T("alert_disassembly_paused", meters) + " " + T("disarm_n_left", countdown))
                        .font(.footnote).foregroundStyle(Radar.trapSoft)
                }
                Button(T("action_cancel")) { disarm.cancel() }.buttonStyle(RadarOutlineButtonStyle())
            }
        case .capturedWhileDisarming(let t):
            card {
                Text(T("alert_trapped_title")).font(.headline).foregroundStyle(Radar.trap)
                Text(T("alert_entered_danger_zone", t.radiusMeters)).font(.footnote).foregroundStyle(Radar.textSec)
                Button(T("action_close")) { disarm.dismiss() }.buttonStyle(RadarButtonStyle())
            }
        case .complete(let name, _):
            card {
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

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        RadarCard { VStack(spacing: 10) { c() }.frame(maxWidth: .infinity) }
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Full-screen "You've been trapped!" (Android TrappedOverlayCompose).
private struct TrappedOverlay: View {
    let event: TrappedEvent
    let onClose: () -> Void
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Text(event.emoji.isEmpty ? "🪤" : event.emoji).font(.system(size: 96))
            Text(T("label_trapped_title")).font(.largeTitle.weight(.black)).foregroundStyle(Radar.trap)
            if !event.ownerUsername.isEmpty {
                Text(T("label_caught_by", event.ownerUsername)).font(.headline).foregroundStyle(Radar.text)
            }
            Text(effectText).font(.subheadline).foregroundStyle(Radar.textSec).multilineTextAlignment(.center)
            Spacer()
            Button(T("action_close"), action: onClose).buttonStyle(RadarButtonStyle(color: Radar.trap, textColor: .white))
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Radar.bg.ignoresSafeArea())
    }

    private var effectText: String {
        switch event.effectKind {
        case "timeout": return T("label_trapped_effect_timeout", Int(event.effectValue))
        case "laughter": return T("label_trapped_effect_fun")
        default: return T("notif_title_captured")
        }
    }
}

private struct VictorySheet: View {
    let event: CaptureVictoryEvent
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 16) {
            Text(event.emoji.isEmpty ? "🎯" : event.emoji).font(.system(size: 72))
            Text(T("capture_caught_user", event.capturedUsername)).font(.title2.bold()).foregroundStyle(Radar.safe)
            Button(T("action_close")) { dismiss() }.buttonStyle(RadarButtonStyle())
        }
        .padding(28)
        .presentationDetents([.medium])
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
