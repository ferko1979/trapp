import SwiftUI
import FirebaseAuth

/// PT4 daily quests (2026-12-22, port of Android DailyQuests.kt). The server decides everything (which quests,
/// progress, points); the app only shows the state it gets. Off by default
/// (game_settings/global.dailyQuests.enabled): then nothing is visible.
struct Quest: Identifiable {
    let id: String, type: String
    let goal: Int, progress: Int, points: Int
    let done: Bool

    static let icons = ["play_minutes": "🚶", "place": "🪤", "place_new_spot": "📍", "disarm": "🛠️", "reveal": "🔍"]

    init?(_ d: [String: Any]) {
        id = d.string("id"); type = d.string("type")
        goal = max(1, d.int("goal") ?? 1); progress = d.int("progress") ?? 0; points = d.int("points") ?? 0
        done = d.bool("done")
        // A newer type this version can't name is left out.
        if id.isEmpty || Self.icons[type] == nil { return nil }
    }

    var icon: String { done ? "✅" : Self.icons[type] ?? "🎯" }
    var title: String { type == "play_minutes" ? T("quest_play_minutes", goal) : T("quest_\(type)") }
    var hint: String? {
        guard !done, type == "play_minutes" || type == "place_new_spot" else { return nil }
        return T("quest_\(type)_hint")
    }
}

struct QuestDay {
    let day: String
    let endsAt: Date?
    let quests: [Quest]
    let doneCount: Int, total: Int, swapsLeft: Int, bonusPoints: Int
    let bonusCard: Bool, bonusReady: Bool, bonusClaimed: Bool

    init?(_ d: [String: Any]?) {
        guard let d else { return nil }
        quests = d.list("quests").compactMap(Quest.init)
        day = d.string("day"); endsAt = d.date("dayEndsAtMs")
        doneCount = d.int("doneCount") ?? 0; total = d.int("total") ?? quests.count
        swapsLeft = d.int("swapsLeft") ?? 0; bonusPoints = d.int("bonusPoints") ?? 0
        bonusCard = d.bool("bonusCard"); bonusReady = d.bool("bonusReady"); bonusClaimed = d.bool("bonusClaimed")
        if quests.isEmpty { return nil }
    }
}

@MainActor
final class DailyQuestsModel: ObservableObject {
    static let shared = DailyQuestsModel()

    /// nil = nothing to show (switched off, or not loaded yet).
    @Published private(set) var today: QuestDay?
    @Published private(set) var busy = false
    /// Result line inside the sheet (the root toast is hidden by the sheet).
    @Published var note: String?
    /// game_settings dailyQuests.enabled
    @Published private(set) var enabled = false

    private var loadedUid: String?
    /// Grows with every new state: a slower, older answer must not overwrite it.
    private var version = 0
    private var dayTimer: Task<Void, Never>?

    /// getPublicGameSettings → settings (Session.checkAppVersion); missing → off.
    func configure(_ settings: [String: Any]) {
        enabled = settings.map("dailyQuests")?.bool("enabled") ?? false
        if !enabled { clear() }
    }

    /// The map appeared or came back to the foreground: first load, other player, or the day is over.
    func loadIfNeeded() async {
        guard enabled, let uid = Auth.auth().currentUser?.uid else { return }
        if loadedUid != uid { clear(); loadedUid = uid }
        if let today, let end = today.endsAt, end > Date() { return }
        await refresh()
    }

    /// Today's list; the server creates the day on the first call. A failure keeps what is on the screen.
    func refresh() async {
        guard enabled, let uid = Auth.auth().currentUser?.uid else { return }
        let v = version
        guard let r = try? await Backend.call(.getDailyQuests), v == version,
              uid == Auth.auth().currentUser?.uid else { return }
        guard r.bool("enabled") else { enabled = false; clear(); return }
        show(r.map("dailyQuests"))
    }

    /// Extra field of the game callables, present only when a quest moved.
    func onResponse(_ data: [String: Any]) {
        guard enabled, let d = data.map("dailyQuests") else { return }
        show(d)
        guard !d.list("completed").isEmpty else { return }
        let gained = d.map("points")?.int("gained") ?? 0
        Toaster.shared.show("🎯 " + T("quest_done") + (gained > 0 ? " " + T("pts_gained_toast", "\(gained)") : ""), seconds: 4)
    }

    func swap(_ quest: Quest) async {
        await act(.swapDailyQuest, ["questId": quest.id]) { _ in }
    }

    func openChest() async {
        guard let day = today?.day else { return }
        await act(.claimDailyQuestBonus, ["day": day]) { r in
            if r.bool("alreadyClaimed") { return }
            let gained = r.map("points")?.int("gained") ?? 0
            var won: [String] = []
            if gained > 0 { won.append(T("pts_gained_toast", "\(gained)")) }
            if (r.int("cardsGranted") ?? 0) > 0 { won.append(T("quest_chest_card")) }
            self.note = "🎁 " + won.joined(separator: " · ")
        }
    }

    private func act(_ fn: Fn, _ body: [String: Any], _ onOk: @MainActor ([String: Any]) -> Void) async {
        guard !busy else { return }
        busy = true; note = nil
        defer { busy = false }
        do {
            let r = try await Backend.call(fn, body)
            show(r.map("dailyQuests"))
            onOk(r)
        } catch {
            let reason = (FunctionsFailure(error).details as? [String: Any])?.str("reason")
            if reason == "no_alternative" { note = T("quest_swap_none"); return }
            if reason == nil { note = ServerErrorText.of(error) }
            await refresh()   // the list on the screen was out of date
        }
    }

    private func show(_ d: [String: Any]?) {
        guard let new = QuestDay(d) else { return }
        version += 1
        today = new
        dayTimer?.cancel()
        guard let end = new.endsAt else { return }
        // New day: fetched within a minute after midnight, spread so that not every player asks at once.
        let wait = max(60, end.timeIntervalSinceNow + 2 + Double.random(in: 0..<60))
        dayTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { await self?.refresh() }
        }
    }

    private func clear() {
        version += 1
        dayTimer?.cancel(); dayTimer = nil
        today = nil; note = nil; loadedUid = nil
    }
}

/// "Quests 1/3" under the top bar of the map.
struct QuestChip: View {
    @ObservedObject private var model = DailyQuestsModel.shared
    let onOpen: () -> Void

    var body: some View {
        if let day = model.today {
            let color = day.bonusReady ? Radar.gold : day.bonusClaimed ? Radar.safe : Radar.accent
            Button(action: onOpen) {
                Text((day.bonusReady ? "🎁 " : "🎯 ") + T("quest_chip", day.doneCount, day.total))
                    .font(.footnote.weight(.semibold)).foregroundStyle(color)
                    .padding(.horizontal, 12).frame(minHeight: 36)
                    .background(Radar.surface.opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(color.opacity(0.45), lineWidth: 1))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DailyQuestsSheet: View {
    @ObservedObject private var model = DailyQuestsModel.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let note = model.note { Text(note).font(.subheadline.weight(.semibold)).foregroundStyle(Radar.gold) }
                    if let day = model.today {
                        ForEach(day.quests) { q in card(q, canSwap: day.swapsLeft > 0 && !q.done) }
                        if day.swapsLeft > 0, day.doneCount < day.total { footnote(T("quest_swap_left", day.swapsLeft)) }
                        chest(day)
                        footnote(T("quest_new_day"))
                    }
                }
                .padding(16)
            }
            .radarBackground()
            .navigationTitle(T("quest_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(T("action_close")) { dismiss() } } }
            .refreshable { await model.refresh() }
        }
        .presentationDetents([.medium, .large])
        .task { model.note = nil; await model.refresh() }
    }

    private func card(_ q: Quest, canSwap: Bool) -> some View {
        RadarCard {
            titleRow("\(q.icon) \(q.title)", points: q.points)
            if let hint = q.hint { Text(hint).font(.footnote).foregroundStyle(Radar.textSec) }
            ProgressView(value: Double(min(q.progress, q.goal)), total: Double(q.goal))
                .tint(q.done ? Radar.safe : Radar.accent)
            HStack {
                Text(verbatim: "\(q.progress) / \(q.goal)").font(.footnote.monospacedDigit()).foregroundStyle(Radar.textSec)
                Spacer()
                if canSwap {
                    Button("🔄 " + T("quest_swap")) { Task { await model.swap(q) } }
                        .font(.subheadline).foregroundStyle(Radar.accent).disabled(model.busy)
                }
            }
        }
    }

    private func chest(_ day: QuestDay) -> some View {
        RadarCard {
            titleRow("🎁 " + T("quest_chest_title"), points: day.bonusPoints)
            if day.bonusCard { Text("⏱ " + T("quest_chest_card")).font(.footnote).foregroundStyle(Radar.textSec) }
            if day.bonusReady {
                Button(T("quest_chest_open")) { Task { await model.openChest() } }
                    .buttonStyle(RadarButtonStyle(color: Radar.gold)).disabled(model.busy)
            } else {
                Text(T(day.bonusClaimed ? "quest_chest_opened" : "quest_chest_info"))
                    .font(.footnote).foregroundStyle(Radar.textSec)
            }
        }
    }

    private func titleRow(_ title: String, points: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline).foregroundStyle(Radar.text)
            Spacer(minLength: 8)
            if points > 0 { Text(T("pts_gained_toast", "\(points)")).font(.footnote.bold()).foregroundStyle(Radar.gold) }
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Radar.textMuted)
    }
}
