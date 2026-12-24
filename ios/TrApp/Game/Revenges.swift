import SwiftUI
import FirebaseAuth

/// PT5 revenge (2026-12-22, port of Android Revenges.kt). A player's trap caught me → for a while my next capture
/// of them is worth more, once. The server decides everything; the app only lists names and the time left, never a
/// place. Off by default (game_settings/global.revenge.enabled): then nothing is visible.
struct RevengeEntry: Identifiable {
    let id: String, username: String
    let expiresAt: Date
    let multiplier: Int
    /// 12-23: end of my running capture stop, the time is counted from there; nil = no stop.
    let startsAt: Date?

    init?(_ d: [String: Any]) {
        guard let end = d.date("expiresAtMs"), !d.string("id").isEmpty else { return nil }
        id = d.string("id"); username = d.string("username")
        expiresAt = end; multiplier = d.int("multiplier") ?? 2
        startsAt = d.date("startsAtMs")
    }
}

enum RevengeText {
    static func title(_ gentle: Bool) -> String { T(gentle ? "revenge_title_gentle" : "revenge_title") }
    static func badge(_ multiplier: Int, gentle: Bool) -> String {
        "🔥 " + T(gentle ? "revenge_exclaim_gentle" : "revenge_exclaim") + " " + points(multiplier)
    }
    static func points(_ multiplier: Int) -> String {
        multiplier == 2 ? T("revenge_double") : T("revenge_times", multiplier)
    }
}

@MainActor
final class RevengesModel: ObservableObject {
    static let shared = RevengesModel()

    /// The live ones, soonest to expire first; empty = no chip.
    @Published private(set) var live: [RevengeEntry] = []
    /// Gentle wording for minors ("Comeback").
    @Published private(set) var gentle = false
    /// game_settings revenge.enabled
    @Published private(set) var enabled = false

    private var loadedUid: String?
    /// Grows with every request: a slower, older answer must not overwrite a newer one.
    private var version = 0
    private var expiryTimer: Task<Void, Never>?

    /// getPublicGameSettings → settings (Session.checkAppVersion); missing → off.
    func configure(_ settings: [String: Any]) {
        enabled = settings.map("revenge")?.bool("enabled") ?? false
        if !enabled { clear() }
    }

    /// Map start, return to the foreground, just caught. A failure keeps what is on the screen.
    func refresh() async {
        guard enabled, let uid = Auth.auth().currentUser?.uid else { return }
        if loadedUid != uid { clear(); loadedUid = uid }
        version += 1
        let v = version
        guard let r = try? await Backend.call(.getMyRevenges), v == version,
              uid == Auth.auth().currentUser?.uid else { return }
        guard r.bool("enabled") else { enabled = false; clear(); return }
        gentle = r.bool("gentle")
        show(r.list("revenges").compactMap(RevengeEntry.init))
        // The "caught someone" screen only opens from a tapped or foreground push: otherwise the badge is a toast, once.
        for d in r.list("done") where Self.markSeen(d.string("id")) {
            Toaster.shared.show(RevengeText.badge(d.int("multiplier") ?? 2, gentle: gentle), seconds: 5)
        }
    }

    /// Shows the unexpired ones and comes back when the first of them runs out.
    private func show(_ all: [RevengeEntry]) {
        let now = Date()
        live = all.filter { $0.expiresAt > now }
        expiryTimer?.cancel()
        guard let next = live.map(\.expiresAt).min() else { return }
        expiryTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(next.timeIntervalSince(now) + 0.5))
            guard !Task.isCancelled, let self else { return }
            self.show(self.live)
        }
    }

    private func clear() {
        version += 1
        expiryTimer?.cancel(); expiryTimer = nil
        live = []; loadedUid = nil
    }

    nonisolated private static let seenKey = "revenge_seen"

    /// true = the badge of this revenge has not been shown yet (and from now on it counts as shown).
    @discardableResult
    nonisolated static func markSeen(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        let seen = UserDefaults.standard.stringArray(forKey: seenKey) ?? []
        if seen.contains(id) { return false }
        UserDefaults.standard.set(Array((seen + [id]).suffix(50)), forKey: seenKey)
        return true
    }
}

/// "Revenge · 2" under the quests chip of the map.
struct RevengeChip: View {
    @ObservedObject private var model = RevengesModel.shared
    let onOpen: () -> Void

    var body: some View {
        if !model.live.isEmpty {
            Button(action: onOpen) {
                Text(verbatim: "🔥 \(RevengeText.title(model.gentle)) · \(model.live.count)")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Radar.gold)
                    .padding(.horizontal, 12).frame(minHeight: 36)
                    .background(Radar.surface.opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(Radar.gold.opacity(0.45), lineWidth: 1))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Time left as a clock ("23:59:58"); stands at zero when it is over.
struct RevengeCountdown: View {
    let until: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(verbatim: "⏳ " + Self.clock(until.timeIntervalSince(context.date)))
                .font(.subheadline.monospacedDigit()).foregroundStyle(Radar.text)
        }
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// While my capture stop runs: the revenge time starts at its end (12-23). Afterwards `otherwise`, or nothing.
struct RevengeStopNote: View {
    let startsAt: Date?
    var otherwise: String? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let text = CaptureStop.secondsLeft(startsAt, now: context.date) > 0 ? T("revenge_after_stop") : otherwise {
                Text(text).font(.footnote).foregroundStyle(Radar.textSec)
            }
        }
    }
}

/// On the "You've been trapped!" screen: a revenge is open, and how long.
struct RevengeHint: View {
    let expiresAt: Date
    let gentle: Bool
    var startsAt: Date? = nil

    var body: some View {
        VStack(spacing: 4) {
            Text(verbatim: "🔥 " + RevengeText.title(gentle)).font(.subheadline.bold()).foregroundStyle(Radar.gold)
            RevengeStopNote(startsAt: startsAt, otherwise: T("revenge_hint")).multilineTextAlignment(.center)
            RevengeCountdown(until: expiresAt)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Radar.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Radar.gold.opacity(0.6), lineWidth: 1))
    }
}

/// On the "caught someone" screen: "Revenge! Double points".
struct RevengeBadge: View {
    let multiplier: Int
    let gentle: Bool

    var body: some View {
        Text(verbatim: RevengeText.badge(multiplier, gentle: gentle))
            .font(.subheadline.bold()).foregroundStyle(Radar.gold).multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Radar.surface, in: Capsule())
            .overlay(Capsule().stroke(Radar.gold.opacity(0.6), lineWidth: 1))
    }
}

/// Who may be struck back and how long. Never where they are.
struct RevengeSheet: View {
    @ObservedObject private var model = RevengesModel.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(T("revenge_info")).font(.footnote).foregroundStyle(Radar.textSec)
                    ForEach(model.live) { r in
                        RadarCard {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(r.username.isEmpty ? T("safety_player_fallback") : r.username)
                                        .font(.headline).foregroundStyle(Radar.text)
                                    Spacer(minLength: 8)
                                    Text(RevengeText.points(r.multiplier)).font(.footnote.bold()).foregroundStyle(Radar.gold)
                                }
                                RevengeCountdown(until: r.expiresAt)
                                RevengeStopNote(startsAt: r.startsAt)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .radarBackground()
            .navigationTitle(RevengeText.title(model.gentle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(T("action_close")) { dismiss() } } }
            .refreshable { await model.refresh() }
        }
        .presentationDetents([.medium, .large])
        .task { await model.refresh() }
        // The last one ran out: nothing left to show.
        .onChange(of: model.live.isEmpty) { _, empty in if empty { dismiss() } }
    }
}
