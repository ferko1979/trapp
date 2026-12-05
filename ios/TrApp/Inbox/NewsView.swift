import SwiftUI
import FirebaseAuth
import FirebaseFirestore

/// One users/{uid}/inbox_news item (Android NewsItem). Supports both the nested `cta` map and the
/// older flat ctaType / packageId / url fields.
struct NewsItem: Identifiable, Equatable {
    let id: String
    let broadcastId: String
    let category: String
    let title: String
    let body: String
    let longText: String
    let imageUrl: String
    let ctaType: String
    let url: String
    let packageId: String
    let discountCode: String
    let ctaLabel: String
    let createdAt: Date?
    let expiresAt: Date?
    let read: Bool

    static let ctaSubscription = DeepLinks.ctaSubscription
    static let ctaURL = DeepLinks.ctaURL

    init?(_ doc: DocumentSnapshot) {
        let d = doc.data() ?? [:]
        let title = d.string("title"), body = d.string("body")
        if title.trimmingCharacters(in: .whitespaces).isEmpty && body.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        let cta = d["cta"] as? [String: Any] ?? [:]
        func ctaStr(_ k: String) -> String { cta.str(k).flatMap { $0.isEmpty ? nil : $0 } ?? d.string(k) }
        id = doc.documentID
        broadcastId = d.str("broadcastId").flatMap { $0.isEmpty ? nil : $0 } ?? doc.documentID
        category = d.string("category")
        self.title = title; self.body = body
        longText = d.string("longText"); imageUrl = d.string("imageUrl")
        ctaType = cta.str("type").flatMap { $0.isEmpty ? nil : $0 } ?? d.str("ctaType").flatMap { $0.isEmpty ? nil : $0 } ?? "none"
        url = ctaStr("url")
        packageId = ctaStr("packageId")
        discountCode = ctaStr("discountCode")
        ctaLabel = cta.str("label").flatMap { $0.isEmpty ? nil : $0 } ?? d.string("ctaLabel")
        createdAt = (d["createdAt"] as? Timestamp)?.dateValue()
        expiresAt = (d["expiresAt"] as? Timestamp)?.dateValue()
        read = (d["read"] as? Bool) == true
    }

    /// Only CTAs that lead somewhere get a button (open_app = we are already here).
    var showCta: Bool { ctaType == Self.ctaSubscription || (ctaType == Self.ctaURL && !url.isEmpty) }
    var isExpired: Bool { expiresAt.map { $0 < Date() } ?? false }
}

/// Navigation value for a news item inside the Inbox stack (also used by the push-tap route).
struct NewsRoute: Hashable { let id: String }

/// News tab content (Android NewsActivity): newest first, max 100, expired hidden.
/// The live listener lives in InboxBadgeModel, so the badge and the list share one source.
/// `selectable`: iPad split view — rows are List-selection tags instead of push links.
struct NewsSection: View {
    @EnvironmentObject private var badge: InboxBadgeModel
    var selectable = false

    var body: some View {
        if badge.newsLoading && badge.news.isEmpty {
            HStack { Spacer(); ProgressView().tint(Radar.accent); Spacer() }.listRowBackground(Radar.bg)
        } else if badge.news.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(T(badge.newsFailed ? "news_load_error" : "news_empty_title")).font(.headline).foregroundStyle(Radar.text)
                if !badge.newsFailed { Text(T("news_empty_hint")).font(.subheadline).foregroundStyle(Radar.textSec) }
            }
            .listRowBackground(Radar.bg)
        } else {
            ForEach(badge.news) { item in
                if selectable {
                    NewsRow(item: item).tag(item.id)
                        .listRowBackground(Radar.bg)
                } else {
                    NavigationLink(value: NewsRoute(id: item.id)) { NewsRow(item: item) }
                        .listRowBackground(Radar.bg)
                }
            }
        }
    }
}

struct NewsRow: View {
    let item: NewsItem
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(item.read ? Color.clear : Radar.accent).frame(width: 8, height: 8).padding(.top, 6)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    NewsCategoryChip(category: item.category)
                    Spacer()
                    if let d = item.createdAt {
                        Text(d, format: .dateTime.month(.abbreviated).day()).font(.caption2).foregroundStyle(Radar.textMuted)
                    }
                }
                Text(item.title).font(.subheadline.weight(item.read ? .regular : .bold)).foregroundStyle(Radar.text)
                if !item.body.isEmpty {
                    Text(item.body).font(.caption).foregroundStyle(Radar.textSec).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct NewsCategoryChip: View {
    let category: String
    var body: some View {
        let (key, color): (String, Color) = switch category {
        case "news": ("news_cat_news", Radar.accent)
        case "update": ("news_cat_update", Radar.safe)
        case "offer": ("news_cat_offer", Radar.gold)
        case "event": ("news_cat_event", Radar.trapSoft)
        default: ("news_cat_other", Radar.textSec)
        }
        Text(T(key).uppercased(with: L10n.shared.locale))
            .font(.caption2.weight(.bold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
    }
}

/// Detail; opening marks the item read (only the `read` field — the rules allow nothing else).
struct NewsDetailView: View {
    let item: NewsItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                NewsCategoryChip(category: item.category)
                Text(item.title).font(.title3.bold()).foregroundStyle(Radar.text)
                if let d = item.createdAt {
                    Text(d, format: .dateTime.year().month().day().hour().minute()).font(.caption).foregroundStyle(Radar.textMuted)
                }
                if let url = URL(string: item.imageUrl), !item.imageUrl.isEmpty {
                    AsyncImage(url: url) { img in img.resizable().scaledToFit() } placeholder: { Radar.surface2.frame(height: 160) }
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                if !item.body.isEmpty { Text(item.body).foregroundStyle(Radar.text) }
                if !item.longText.isEmpty { LegalMarkdown(content: item.longText) }
                if item.showCta {
                    Button(item.ctaLabel.isEmpty
                           ? T(item.ctaType == NewsItem.ctaSubscription ? "news_go_subscription" : "news_open_link")
                           : item.ctaLabel) {
                        // Subscription sheet (package preselected, coupon prefilled) or Safari.
                        DeepLinks.shared.openCta(type: item.ctaType, packageId: item.packageId,
                                                 code: item.discountCode, url: item.url)
                    }
                    .buttonStyle(RadarButtonStyle()).padding(.top, 8)
                }
            }
            .padding(20)
        }
        .radarBackground()
        .navigationTitle(T("news_title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { markRead() }
    }

    private func markRead() {
        guard !item.read, let uid = Auth.auth().currentUser?.uid else { return }
        Firestore.firestore().collection("users").document(uid).collection("inbox_news").document(item.id)
            .updateData(["read": true]) { _ in /* non-critical: stays unread */ }
    }
}
