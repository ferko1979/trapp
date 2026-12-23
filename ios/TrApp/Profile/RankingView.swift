import SwiftUI
import FirebaseAuth

/// Leaderboards (Android RankingActivity): Global (getPointsLeaderboard with period filter,
/// legacy getGlobalLeaderboard fallback), Friends (getFriendsLeaderboard), Alliance (getMyRankSummary).
/// PT7: while the monthly seasons are on, Friends has the periods too, and the season panel is above the rows.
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
    /// nil = switched off (or not known yet) → the screen is as before.
    @State private var season: Season?
    @State private var seasonLoaded = false
    /// PT8: my place and points in the weekly list, for the share button.
    @State private var myWeek: (rank: Int, points: Int)?
    @State private var periodPicked = false
    private var friendsPeriod: String { season == nil ? "all" : period }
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
                if tab == 0 || (tab == 1 && season != nil) {
                    Picker("", selection: Binding(get: { period }, set: { period = $0; periodPicked = true })) {
                        if season == nil {
                            Text(T("pts_period_all")).tag("all")
                            Text(T("pts_period_week")).tag("week")
                            Text(T("pts_period_month")).tag("month")
                        } else {
                            Text(T("pts_period_week")).tag("week")
                            Text(T("season_title")).tag("month")
                            Text(T("pts_period_all")).tag("all")
                        }
                    }
                    .pickerStyle(.segmented).padding(.horizontal).padding(.top, 8)
                }
                if tab == 0, period == "week", let my = myWeek {
                    ShareButton(item: ShareItem(kind: .week, emoji: "🏆", headline: "#\(my.rank)",
                                                detail: "\(T("pts_period_week")) · \(T("season_points")): \(my.points.formatted())",
                                                message: T("share_rank_week", my.rank)))
                        .padding(.top, 8)
                }
                content(tab == 0 ? global : tab == 1 ? friends : alliance)
            }
            .radarBackground()
            .navigationTitle(T("title_ranking"))
            .playerSafety(report: $report, block: $block)
            .task(id: period) { await loadGlobal() }
            .task(id: "\(seasonLoaded) \(friendsPeriod)") { if seasonLoaded { await loadFriends() } }
            .task { await loadAlliance() }
            .task {
                season = await Season.load()
                // With the seasons on, the screen opens on the running season.
                if season != nil && !periodPicked { period = "month" }
                seasonLoaded = true
            }
        }
    }

    @ViewBuilder private func content(_ s: LoadState) -> some View {
        switch s {
        case .loading:
            ProgressView().tint(Radar.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty(let msg), .error(let msg):
            VStack(spacing: 0) {
                if let season, tab != 2, period != "all" {
                    SeasonHeader(season: season, period: period, everybody: tab == 0).padding(.horizontal).padding(.top, 8)
                }
                Text(msg).foregroundStyle(Radar.textSec).multilineTextAlignment(.center).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .loaded(let entries, let subtitle):
            List {
                if let season, period != "all" {
                    SeasonHeader(season: season, period: period, everybody: tab == 0).listRowBackground(Radar.bg)
                }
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
            .refreshable {
                if tab == 0 { await loadGlobal() } else if tab == 1 { await loadFriends() }
                if season != nil, let s = await Season.load() { season = s }
            }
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

    private func position(_ rank: Int?, _ points: Int) -> String {
        rank.map { T("pts_lb_my_position", $0, points.formatted()) } ?? T("pts_lb_not_ranked", points.formatted())
    }

    private func loadGlobal() async {
        let period = period // the picker can change while the server answers
        global = .loading
        myWeek = nil
        do {
            let d = try await Backend.call(.getPointsLeaderboard, ["period": period])
            if d["ok"] as? Bool == false { throw URLError(.badServerResponse) }
            guard period == self.period else { return }
            let list = entries(d.list("top"), pointsKey: "points")
            let me = d.map("me")
            if period == "week", let rank = me?.int("rank") { myWeek = (rank, me?.int("points") ?? 0) }
            let mine: String? = myUid.isEmpty ? nil : position(me?.int("rank"), me?.int("points") ?? 0)
            global = list.isEmpty ? .empty(T("rank_no_global")) : .loaded(list, mine)
        } catch {
            do {
                guard period == self.period else { return }
                let d = try await Backend.call(.getGlobalLeaderboard)
                guard period == self.period else { return }
                let list = entries(d.list("top"), pointsKey: "xp")
                global = list.isEmpty ? .empty(T("rank_no_global")) : .loaded(list, period != "all" ? T("pts_lb_fallback") : nil)
            } catch {
                global = .error(ServerErrorText.of(error, fallback: "rank_load_failed"))
            }
        }
    }

    private func loadFriends() async {
        guard !myUid.isEmpty else { friends = .empty(T("rank_sign_in_friends")); return }
        let asked = friendsPeriod
        friends = .loading
        do {
            let d = try await Backend.call(.getFriendsLeaderboard, asked == "all" ? nil : ["period": asked])
            guard asked == friendsPeriod else { return }
            guard d.bool("hasFriends") else { friends = .empty(T("rank_no_friends_hint")); return }
            let timed = d.str("period") != nil // PT7: points of this week / month
            let list = entries(d.list("top"), pointsKey: timed ? "points" : "xp")
            var mine: String?
            if timed {
                mine = position(d.map("me")?.int("rank"), d.map("me")?.int("points") ?? 0)
            } else if season != nil, let my = list.first(where: { $0.isMe }) {
                mine = position(my.rank, my.points)
            }
            friends = list.isEmpty ? .empty(mine ?? T("rank_no_friends")) : .loaded(list, mine)
        } catch {
            guard asked == friendsPeriod else { return }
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
