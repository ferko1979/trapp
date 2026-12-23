import SwiftUI

/// PT7 (2026-12-22): monthly season = the calendar month, closed by the server (functions/src/seasons.ts).
/// Off by default (game_settings/global.seasons.enabled): then `load()` gives nil and every screen is as before.
struct Season {
    struct Badge: Identifiable {
        let key: String, top: Bool, rank: Int, topN: Int
        var id: String { "\(key)-\(top)" }
    }
    struct Past { let key: String, rank: Int?, points: Int, activeDays: Int }

    let key: String, endsAt: Date, rank: Int?, points: Int, activeDays: Int, minActiveDays: Int
    let previous: Past?, previousPending: Bool, badges: [Badge]
    let weekEndsAt: Date, rewardTopN: Int, rewardCards: Int

    /// nil = switched off, or the server does not know it yet / could not answer.
    static func load() async -> Season? {
        guard let r = try? await Backend.call(.getMySeason), r.bool("enabled"), let s = r.map("season") else { return nil }
        let week = r.map("weekly"), reward = week?.map("reward")
        return Season(
            key: s.string("key"), endsAt: s.date("endsAtMs") ?? Date(), rank: s.int("rank"), points: s.int("points") ?? 0,
            activeDays: s.int("activeDays") ?? 0, minActiveDays: s.int("minActiveDays") ?? 0,
            previous: r.map("previous").map {
                Past(key: $0.string("key"), rank: $0.int("rank"), points: $0.int("points") ?? 0, activeDays: $0.int("activeDays") ?? 0)
            },
            previousPending: r.bool("previousPending"),
            badges: r.list("badges").map {
                Badge(key: $0.string("key"), top: $0.string("kind") == "top", rank: $0.int("rank") ?? 0, topN: $0.int("topN") ?? 10)
            },
            weekEndsAt: week?.date("endsAtMs") ?? Date(), rewardTopN: reward?.int("topN") ?? 0, rewardCards: reward?.int("cards") ?? 0)
    }

    /// "2026-12" → "December 2026" in the language of the app.
    static func name(_ key: String, _ locale: Locale) -> String {
        let p = key.split(separator: "-").compactMap { Int($0) }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        guard p.count == 2, let d = cal.date(from: DateComponents(year: p[0], month: p[1], day: 15)) else { return key }
        return d.formatted(.dateTime.year().month(.wide).locale(locale))
    }

    /// "3 days, 4 hr": the two largest units, at least one minute.
    static func left(_ end: Date, _ locale: Locale) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = locale
        let f = DateComponentsFormatter()
        f.calendar = cal
        f.unitsStyle = .short
        f.maximumUnitCount = 2
        f.allowedUnits = [.day, .hour, .minute]
        return f.string(from: max(60, end.timeIntervalSinceNow)) ?? ""
    }
}

/// Above the rows: time left, the weekly reward, and in the monthly view my season + the last result.
struct SeasonHeader: View {
    @EnvironmentObject private var l10n: L10n
    let season: Season
    let period: String
    let everybody: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("⏳ \(T("season_left")): \(Season.left(period == "week" ? season.weekEndsAt : season.endsAt, l10n.locale))")
                .font(.footnote).foregroundStyle(Radar.textSec)
            if period == "week" {
                if everybody && season.rewardTopN > 0 {
                    Text("🎁 \(T("season_reward", season.rewardTopN)): \(T("quest_chest_card")) ×\(season.rewardCards)")
                        .font(.footnote).foregroundStyle(Radar.gold)
                }
            } else {
                panel
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(T("season_title")) · \(Season.name(season.key, l10n.locale))").font(.headline).foregroundStyle(Radar.text)
            HStack(alignment: .top) {
                value(T("season_rank"), season.rank.map { "#\($0)" } ?? "–")
                value(T("season_points"), season.points.formatted())
                value(T("season_days"), "\(season.activeDays)/\(season.minActiveDays)")
            }
            ProgressView(value: Double(min(season.activeDays, max(1, season.minActiveDays))), total: Double(max(1, season.minActiveDays)))
                .tint(Radar.accent)
            if let rank = season.rank {
                ShareButton(item: ShareItem(kind: .season, emoji: "🏆", headline: "#\(rank)",
                                            detail: "\(Season.name(season.key, l10n.locale)) · \(T("season_points")): \(season.points.formatted())",
                                            message: T("share_rank_season", rank)))
            }
            if season.activeDays < season.minActiveDays { small(T("season_hint", season.minActiveDays)) }
            if let p = season.previous {
                small("\(T("season_prev")) (\(Season.name(p.key, l10n.locale))): " + (p.rank.map { "#\($0) · " } ?? "")
                    + "\(T("season_points")): \(p.points.formatted()) · \(T("season_days")): \(p.activeDays)")
            } else if season.previousPending {
                small(T("season_pending"))
            }
        }
        .padding(12)
        .background(Radar.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func small(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Radar.textSec)
    }

    private func value(_ label: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(Radar.textMuted)
            Text(v).font(.title3.monospacedDigit().bold()).foregroundStyle(Radar.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Profile: badges of the closed seasons, newest first. Hidden while the feature is off or there are none.
struct SeasonBadgesSection: View {
    @EnvironmentObject private var l10n: L10n
    let badges: [Season.Badge]

    var body: some View {
        if !badges.isEmpty {
            Section(T("season_badges")) {
                ForEach(badges) { b in
                    LabeledContent(b.top ? "🏆 \(T("season_badge_top", b.topN)) · #\(b.rank)" : "🎖️ \(T("season_badge_part"))",
                                   value: Season.name(b.key, l10n.locale))
                    ShareButton(item: ShareItem(
                        kind: .award, emoji: b.top ? "🏆" : "🎖️",
                        headline: b.top ? "\(T("season_badge_top", b.topN)) · #\(b.rank)" : T("season_badge_part"),
                        detail: Season.name(b.key, l10n.locale), message: T("share_msg_award")))
                }
            }
            .listRowBackground(Radar.surface)
        }
    }
}
