import SwiftUI
import FirebaseAuth

/// Leaderboards (Android RankingActivity): Global (getPointsLeaderboard with period filter,
/// legacy getGlobalLeaderboard fallback), Friends (getFriendsLeaderboard), Alliance (getMyRankSummary).
struct RankingView: View {
    struct Entry: Identifiable {
        let rank: Int, uid: String, name: String, captures: Int, points: Int, isMe: Bool
        var id: String { "\(rank)-\(uid)" }
    }
    enum LoadState { case loading, empty(String), loaded([Entry], String?), error(String) }

    @State private var tab = 0
    @State private var period = "all"
    @State private var global: LoadState = .loading
    @State private var friends: LoadState = .loading
    @State private var alliance: LoadState = .loading
    @State private var report: SafetyTarget?
    @State private var block: SafetyTarget?
    private var myUid: String { Auth.auth().currentUser?.uid ?? "" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text(T("tab_global")).tag(0)
                    Text(T("tab_friends_rank")).tag(1)
                    Text(T("tab_alliance")).tag(2)
                }
                .pickerStyle(.segmented).padding(.horizontal).padding(.top, 8)
                if tab == 0 {
                    Picker("", selection: $period) {
                        Text(T("pts_period_all")).tag("all")
                        Text(T("pts_period_week")).tag("week")
                        Text(T("pts_period_month")).tag("month")
                    }
                    .pickerStyle(.segmented).padding(.horizontal).padding(.top, 8)
                }
                content(tab == 0 ? global : tab == 1 ? friends : alliance)
            }
            .radarBackground()
            .navigationTitle(T("title_ranking"))
            .playerSafety(report: $report, block: $block)
            .task(id: period) { await loadGlobal() }
            .task { await loadFriends(); await loadAlliance() }
        }
    }

    @ViewBuilder private func content(_ s: LoadState) -> some View {
        switch s {
        case .loading:
            ProgressView().tint(Radar.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty(let msg), .error(let msg):
            Text(msg).foregroundStyle(Radar.textSec).multilineTextAlignment(.center).padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let entries, let subtitle):
            List {
                if let subtitle { Text(subtitle).font(.subheadline.bold()).foregroundStyle(Radar.accent).listRowBackground(Radar.bg) }
                ForEach(entries) { e in
                    HStack(spacing: 12) {
                        Text(e.rank <= 3 ? ["🥇", "🥈", "🥉"][e.rank - 1] : "#\(e.rank)")
                            .font(.headline).frame(width: 44, alignment: .leading).foregroundStyle(Radar.textSec)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.name).font(e.isMe ? .headline : .body).foregroundStyle(e.isMe ? Radar.accent : Radar.text)
                            Text("🪤 \(e.captures)").font(.caption).foregroundStyle(Radar.textMuted)
                        }
                        Spacer()
                        Text(e.points.formatted()).font(.headline.monospacedDigit()).foregroundStyle(Radar.gold)
                    }
                    .listRowBackground(e.isMe ? Radar.surface2 : Radar.bg)
                    .contextMenu {
                        // J3: long-press another player → report / block.
                        if !e.isMe && !e.uid.isEmpty {
                            Button { report = SafetyTarget(uid: e.uid, username: e.name) } label: {
                                Label(T("safety_report"), systemImage: "flag")
                            }
                            Button(role: .destructive) { block = SafetyTarget(uid: e.uid, username: e.name) } label: {
                                Label(T("safety_block"), systemImage: "hand.raised")
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { if tab == 0 { await loadGlobal() } else if tab == 1 { await loadFriends() } }
        }
    }

    private func entries(_ list: [[String: Any]], pointsKey: String) -> [Entry] {
        list.enumerated().map { i, m in
            let uid = m.string("uid")
            return Entry(rank: m.int("rank") ?? i + 1, uid: uid,
                         name: m.string("displayName").isEmpty ? "Anonymous" : m.string("displayName"),
                         captures: m.int("captureCount") ?? 0, points: m.int(pointsKey) ?? 0,
                         isMe: m.bool("isMe") || uid == myUid)
        }
    }

    private func loadGlobal() async {
        global = .loading
        do {
            let d = try await Backend.call(.getPointsLeaderboard, ["period": period])
            if d["ok"] as? Bool == false { throw URLError(.badServerResponse) }
            let list = entries(d.list("top"), pointsKey: "points")
            let me = d.map("me")
            let mine: String? = myUid.isEmpty ? nil : (me?.int("rank")).map {
                T("pts_lb_my_position", $0, (me?.int("points") ?? 0).formatted())
            } ?? T("pts_lb_not_ranked", (me?.int("points") ?? 0).formatted())
            global = list.isEmpty ? .empty(T("rank_no_global")) : .loaded(list, mine)
        } catch {
            do {
                let d = try await Backend.call(.getGlobalLeaderboard)
                let list = entries(d.list("top"), pointsKey: "xp")
                global = list.isEmpty ? .empty(T("rank_no_global")) : .loaded(list, period != "all" ? T("pts_lb_fallback") : nil)
            } catch {
                global = .error(ServerErrorText.of(error, fallback: "rank_load_failed"))
            }
        }
    }

    private func loadFriends() async {
        guard !myUid.isEmpty else { friends = .empty(T("rank_sign_in_friends")); return }
        do {
            let d = try await Backend.call(.getFriendsLeaderboard)
            guard d.bool("hasFriends") else { friends = .empty(T("rank_no_friends_hint")); return }
            let list = entries(d.list("top"), pointsKey: "xp")
            friends = list.isEmpty ? .empty(T("rank_no_friends")) : .loaded(list, nil)
        } catch {
            friends = .error(ServerErrorText.of(error, fallback: "rank_load_failed"))
        }
    }

    /// Android shows only the alliance position (the full list needs the group id).
    private func loadAlliance() async {
        guard !myUid.isEmpty else { alliance = .empty(T("rank_sign_in_alliance")); return }
        do {
            let d = try await Backend.call(.getMyRankSummary)
            guard let group = d.str("allyGroupName"), !group.isEmpty else { alliance = .empty(T("rank_no_alliance")); return }
            if let rank = d.int("allyRank"), let total = d.int("allyTotal") {
                alliance = .empty(T("rank_alliance_position", group, rank, total))
            } else {
                alliance = .empty(T("rank_not_enough_members"))
            }
        } catch {
            alliance = .error(ServerErrorText.of(error, fallback: "rank_load_failed"))
        }
    }
}
