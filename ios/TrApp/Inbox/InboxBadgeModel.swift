import Foundation
import FirebaseAuth
import FirebaseFirestore

/// Unread counter for the Inbox tab (Android InboxBadgeViewModel) plus the news list
/// (Android NewsActivity reads the same users/{uid}/inbox_news collection).
@MainActor
final class InboxBadgeModel: ObservableObject {
    @Published private(set) var unreadMessages = 0
    @Published private(set) var unreadTickets = 0
    @Published private(set) var news: [NewsItem] = []
    @Published private(set) var newsLoading = true
    @Published private(set) var newsFailed = false
    var unreadNews: Int { news.filter { !$0.read }.count }
    var total: Int { unreadMessages + unreadTickets + unreadNews }

    private var listeners: [ListenerRegistration] = []

    func start() {
        guard listeners.isEmpty, let uid = Auth.auth().currentUser?.uid else { return }
        let db = Firestore.firestore()
        // Direct chats: unread, and the last message was not mine.
        listeners.append(db.collection("conversations").whereField("participants", arrayContains: uid)
            .addSnapshotListener { [weak self] snap, _ in
                guard let snap else { return }
                let n = snap.documents.filter { d in
                    (d.get("unread") as? Bool) == true && (d.get("kind") as? String) == "direct"
                        && (d.get("lastMessageBy") as? String) != uid
                }.count
                Task { @MainActor in self?.unreadMessages = n }
            })
        // Support tickets with an unread admin reply.
        listeners.append(db.collection("support_tickets").whereField("uid", isEqualTo: uid)
            .whereField("hasUnreadUser", isEqualTo: true)
            .addSnapshotListener { [weak self] snap, _ in
                guard let snap else { return }
                let n = snap.count
                Task { @MainActor in self?.unreadTickets = n }
            })
        // News inbox: newest first, max 100; expired items are hidden and not counted.
        listeners.append(db.collection("users").document(uid).collection("inbox_news")
            .order(by: "createdAt", descending: true).limit(to: 100)
            .addSnapshotListener { [weak self] snap, err in
                let items = snap?.documents.compactMap { NewsItem($0) }.filter { !$0.isExpired }
                Task { @MainActor in
                    guard let self else { return }
                    self.newsLoading = false
                    if let items, err == nil {
                        self.news = items
                        self.newsFailed = false
                    } else {
                        self.newsFailed = self.news.isEmpty
                    }
                }
            })
    }

    func stop() {
        listeners.forEach { $0.remove() }
        listeners = []
        news = []
        newsLoading = true
    }
}
