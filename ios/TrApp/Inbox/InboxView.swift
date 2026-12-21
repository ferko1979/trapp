import SwiftUI
import FirebaseAuth

// MARK: Models (listMyConversations, getConversationThread, listMySupportTickets, getSupportTicketThread)

struct ConversationItem: Identifiable {
    let id, kind, otherUid, otherUsername, lastMessageText, supportTicketId: String
    let unread: Bool
    let lastMessageAt: Date?
    init(_ m: [String: Any]) {
        id = m.string("id"); kind = m.string("kind", "direct"); otherUid = m.string("otherUid")
        otherUsername = m.string("otherUsername"); lastMessageText = m.string("lastMessageText")
        supportTicketId = m.string("supportTicketId"); unread = m.bool("unread"); lastMessageAt = m.date("lastMessageAtEpochMs")
    }
}

struct ChatMessage: Identifiable {
    let id, senderUid, senderName, text: String
    let createdAt: Date?
    let fromSupport: Bool
}

struct SupportTicket: Identifiable {
    let id, ticketNo, category, subject, status: String
    let hasUnreadUser: Bool
    let lastMessageAt: Date?
    init(_ m: [String: Any]) {
        id = m.string("id"); ticketNo = m.string("ticketNo"); category = m.string("category")
        subject = m.string("subject"); status = m.string("status", "open"); hasUnreadUser = m.bool("hasUnreadUser")
        lastMessageAt = m.date("lastMessageAtEpochMs") ?? m.date("createdAtEpochMs")
    }
    var statusText: String {
        switch status {   // same mapping as Android InboxCompose
        case "closed": return T("support_status_closed")
        case "answered": return T("support_status_answered")
        case "waiting_user": return T("support_status_your_turn")
        case "waiting_admin": return T("support_status_awaiting")
        default: return T("support_status_open")
        }
    }
}

enum SupportCategory: String, CaseIterable, Identifiable {
    case bug_report, general, account, email_change, billing
    var id: String { rawValue }
    var label: String {
        switch self {
        case .bug_report: return T("support_cat_bug")
        case .general: return T("support_cat_general")
        case .account: return T("support_cat_account")
        case .email_change: return T("support_cat_email_change")
        case .billing: return T("support_cat_billing")
        }
    }
}

// MARK: Inbox (messages + support tabs)

struct InboxView: View {
    @EnvironmentObject private var badge: InboxBadgeModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ObservedObject private var links = DeepLinks.shared
    @State private var tab = 0
    @State private var path = NavigationPath()
    /// iPad split view: news item shown in the detail column.
    @State private var newsSelection: String?
    @State private var conversations: [ConversationItem] = []
    @State private var tickets: [SupportTicket] = []
    @State private var loading = false
    @State private var error: String?
    @State private var showNewTicket = false

    var body: some View {
        Group {
            if sizeClass == .regular {
                // iPad (and large iPhones in landscape): list on the left, item on the right.
                // Messages / support rows are view links — in the sidebar they open in the detail column.
                NavigationSplitView {
                    inboxList(split: true)
                        .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 480)
                } detail: {
                    NavigationStack { splitDetail }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack(path: $path) {
                    inboxList(split: false)
                        .navigationDestination(for: NewsRoute.self) { route in newsDestination(route.id) }
                }
            }
        }
        .sheet(isPresented: $showNewTicket, onDismiss: { Task { await load() } }) { NewTicketView() }
        .task { await load() }
        .onAppear { openPendingNews() }
        .onChange(of: links.newsId) { _, _ in openPendingNews() }
        .onChange(of: badge.news) { _, _ in openPendingNews() }
    }

    private func inboxList(split: Bool) -> some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text(T("inbox_tab_messages")).tag(0)
                Text(T("inbox_tab_support")).tag(1)
                Text(badge.unreadNews > 0 ? "\(T("news_title")) (\(badge.unreadNews))" : T("news_title")).tag(2)
            }
            .pickerStyle(.segmented).padding()
            Group {
                if split {
                    List(selection: $newsSelection) { listContent(split: true) }
                } else {
                    List { listContent(split: false) }
                }
            }
            .listStyle(.plain)
            .overlay {
                if tab != 2 && loading && (tab == 0 ? conversations.isEmpty : tickets.isEmpty) { ProgressView() }
            }
            .refreshable { await load() }
        }
        .radarBackground()
        .navigationTitle(T("me_inbox"))
        .toolbar {
            if tab == 1 {
                ToolbarItem(placement: .primaryAction) {
                    Button { showNewTicket = true } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel(T("inbox_new_ticket_cta"))
                }
            }
        }
    }

    @ViewBuilder private func listContent(split: Bool) -> some View {
        if tab == 2 {
            NewsSection(selectable: split)
        } else {
            if let error { Text(error).foregroundStyle(Radar.trapSoft) }
            if tab == 0 { messages } else { support }
        }
    }

    @ViewBuilder private var splitDetail: some View {
        if tab == 2, let id = newsSelection {
            newsDestination(id).id(id)
        } else {
            VStack(spacing: 10) {
                Image(systemName: tab == 2 ? "newspaper" : "tray").font(.system(size: 40))
                    .foregroundStyle(Radar.textMuted)
                if tab == 2 { Text(T("news_select_hint")).foregroundStyle(Radar.textSec) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .radarBackground()
        }
    }

    @ViewBuilder private func newsDestination(_ id: String) -> some View {
        if let item = badge.news.first(where: { $0.id == id || $0.broadcastId == id }) {
            NewsDetailView(item: item)
        } else {
            Text(T("news_load_error")).foregroundStyle(Radar.textSec)
                .frame(maxWidth: .infinity, maxHeight: .infinity).radarBackground()
        }
    }

    /// A tapped news push: switch to the news segment and open the item once the listener has it.
    private func openPendingNews() {
        guard let id = links.newsId, !id.isEmpty else { return }
        tab = 2
        guard let item = badge.news.first(where: { $0.id == id || $0.broadcastId == id }) else { return }
        links.newsId = nil
        if sizeClass == .regular {
            newsSelection = item.id
        } else {
            path = NavigationPath()
            path.append(NewsRoute(id: item.id))
        }
    }

    @ViewBuilder private var messages: some View {
        if conversations.isEmpty && !loading {
            emptyRow(T("inbox_empty_messages"), T("inbox_empty_messages_hint"))
        }
        ForEach(conversations) { c in
            NavigationLink {
                if c.kind == "support", !c.supportTicketId.isEmpty {
                    SupportThreadView(ticketId: c.supportTicketId)
                } else {
                    ConversationView(conversationId: c.id, otherUid: c.otherUid, otherUsername: c.otherUsername)
                }
            } label: {
                row(title: c.kind == "support" ? T("inbox_support_conv", c.otherUsername) : "@\(c.otherUsername)",
                    subtitle: c.lastMessageText, date: c.lastMessageAt, unread: c.unread)
            }
        }
    }

    @ViewBuilder private var support: some View {
        Button { showNewTicket = true } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(T("inbox_new_ticket_cta")).font(.headline).foregroundStyle(Radar.accent)
                Text(T("inbox_new_ticket_cta_hint")).font(.caption).foregroundStyle(Radar.textSec)
            }
        }
        if tickets.isEmpty && !loading { emptyRow(T("support_status_open"), T("inbox_support_empty_hint")) }
        ForEach(tickets) { t in
            NavigationLink { SupportThreadView(ticketId: t.id) } label: {
                row(title: T("support_ticket_title", t.ticketNo) + " · " + t.subject,
                    subtitle: t.statusText, date: t.lastMessageAt, unread: t.hasUnreadUser)
            }
        }
    }

    private func row(title: String, subtitle: String, date: Date?, unread: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(unread ? Radar.accent : .clear).frame(width: 8, height: 8).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(unread ? .headline : .body).foregroundStyle(Radar.text).lineLimit(1)
                Text(subtitle).font(.subheadline).foregroundStyle(Radar.textSec).lineLimit(2)
            }
            Spacer()
            if let date { Text(date, style: .relative).font(.caption2).foregroundStyle(Radar.textMuted) }
        }
        .listRowBackground(Radar.bg)
    }

    private func emptyRow(_ title: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).foregroundStyle(Radar.text)
            Text(hint).font(.subheadline).foregroundStyle(Radar.textSec)
        }
        .listRowBackground(Radar.bg)
    }

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            async let c = Backend.call(.listMyConversations)
            async let t = Backend.call(.listMySupportTickets)
            conversations = try await c.list("items").map(ConversationItem.init)
            tickets = try await t.list("items").map(SupportTicket.init)
        } catch {
            self.error = ServerErrorText.of(error)
        }
    }
}

// MARK: Direct chat

struct ConversationView: View {
    let conversationId: String
    let otherUid: String
    let otherUsername: String
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var sending = false
    @State private var report: SafetyTarget?
    @State private var block: SafetyTarget?
    @Environment(\.dismiss) private var dismiss

    /// J3: report (with the conversation as context) / block the other player.
    private var other: SafetyTarget {
        SafetyTarget(uid: otherUid, username: otherUsername, context: ["conversationId": conversationId])
    }

    var body: some View {
        ChatThread(messages: messages, draft: $draft, sending: sending,
                   emptyText: T("chat_thread_empty", otherUsername)) { await send() }
            .navigationTitle("@\(otherUsername)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !otherUid.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { report = other } label: { Label(T("safety_report"), systemImage: "flag") }
                            Button(role: .destructive) { block = other } label: {
                                Label(T("safety_block"), systemImage: "hand.raised")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel(T("action_menu"))
                    }
                }
            }
            .playerSafety(report: $report, block: $block) { dismiss() }
            .task { await load() }
    }

    private func load() async {
        guard let d = try? await Backend.call(.getConversationThread, ["conversationId": conversationId]) else { return }
        let me = Auth.auth().currentUser?.uid
        messages = d.list("messages").map {
            ChatMessage(id: $0.string("id"), senderUid: $0.string("senderUid"),
                        senderName: $0.string("senderUid") == me ? T("chat_you") : $0.string("senderUsername"),
                        text: $0.string("text"), createdAt: $0.date("createdAtEpochMs"), fromSupport: false)
        }
    }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sending = true; defer { sending = false }
        do {
            try await Backend.call(.sendDirectMessageToUid, ["recipientUid": otherUid, "message": text])
            draft = ""
            await load()
        } catch { Toaster.shared.show(ServerErrorText.of(error), seconds: 4) }
    }
}

// MARK: Support

struct SupportThreadView: View {
    let ticketId: String
    @State private var title = ""
    @State private var closed = false
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var sending = false

    var body: some View {
        ChatThread(messages: messages, draft: $draft, sending: sending, emptyText: T("chat_thread_empty_hint"),
                   inputDisabled: closed) { await reply() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .task { await load() }
    }

    private func load() async {
        guard let d = try? await Backend.call(.getSupportTicketThread, ["ticketId": ticketId]) else { return }
        if let t = d.map("ticket") {
            title = T("support_ticket_title", t.string("ticketNo"))
            closed = t.string("status") == "closed"
        }
        messages = d.list("messages").filter { !$0.bool("isInternal") }.map {
            let admin = $0.string("senderType", "user") != "user"
            return ChatMessage(id: $0.string("id"), senderUid: admin ? "support" : "me",
                               senderName: admin ? T("support_sender_admin", $0.string("senderName")) : T("chat_you"),
                               text: $0.string("text"), createdAt: $0.date("createdAtEpochMs"), fromSupport: admin)
        }
        // Marks the mirrored conversation read as well (same as Android).
        _ = try? await Backend.call(.getConversationThread, ["conversationId": "support__\(ticketId)"])
    }

    private func reply() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sending = true; defer { sending = false }
        do {
            try await Backend.call(.replyToSupportTicket, ["ticketId": ticketId, "message": text, "attachments": [Any]()])
            draft = ""
            await load()
        } catch { Toaster.shared.show(ServerErrorText.of(error), seconds: 4) }
    }
}

struct NewTicketView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var category: SupportCategory = .general
    @State private var subject = ""
    @State private var message = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Picker(T("inbox_new_ticket_title"), selection: $category) {
                    ForEach(SupportCategory.allCases) { Text($0.label).tag($0) }
                }
                TextField(T("hint_subject"), text: $subject)
                TextField(T("hint_message"), text: $message, axis: .vertical).lineLimit(5...12)
            }
            .navigationTitle(T("title_create_ticket"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("action_cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("action_submit")) { Task { await submit() } }.disabled(busy)
                }
            }
        }
    }

    private func submit() async {
        guard !subject.trimmingCharacters(in: .whitespaces).isEmpty, !message.trimmingCharacters(in: .whitespaces).isEmpty else {
            Toaster.shared.show(T("support_subject_message_required")); return
        }
        busy = true; defer { busy = false }
        do {
            let r = try await Backend.call(.createSupportTicket, [
                "subject": subject.trimmingCharacters(in: .whitespacesAndNewlines),
                "message": message.trimmingCharacters(in: .whitespacesAndNewlines),
                "category": category.rawValue, "priority": "normal", "attachments": [Any](),
            ])
            Toaster.shared.show(r.str("ticketNo").map { T("support_ticket_submitted_detail", $0) } ?? T("support_ticket_submitted"), seconds: 4)
            dismiss()
        } catch { Toaster.shared.show(ServerErrorText.of(error), seconds: 4) }
    }
}

/// Shared bubble list + input bar.
struct ChatThread: View {
    let messages: [ChatMessage]
    @Binding var draft: String
    let sending: Bool
    let emptyText: String
    var inputDisabled = false
    let onSend: () async -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if messages.isEmpty {
                            Text(emptyText).foregroundStyle(Radar.textSec).padding(.top, 40)
                        }
                        ForEach(messages) { m in bubble(m).id(m.id) }
                    }
                    .padding()
                }
                .onChange(of: messages.count) { _, _ in
                    if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            if !inputDisabled {
                HStack(spacing: 8) {
                    TextField(T("hint_message"), text: $draft, axis: .vertical).lineLimit(1...4).radarField()
                    Button { Task { await onSend() } } label: {
                        Image(systemName: sending ? "hourglass" : "paperplane.fill")
                    }
                    .disabled(sending || draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel(T("action_send"))
                }
                .padding(10).background(Radar.surface)
            }
        }
        .radarBackground()
    }

    private func bubble(_ m: ChatMessage) -> some View {
        let mine = m.senderName == T("chat_you")
        return HStack {
            if mine { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 3) {
                if !mine { Text(m.senderName).font(.caption2).foregroundStyle(m.fromSupport ? Radar.gold : Radar.textMuted) }
                Text(m.text).foregroundStyle(mine ? Radar.onAccent : Radar.text)
                if let d = m.createdAt {
                    Text(d, format: .dateTime.hour().minute()).font(.caption2)
                        .foregroundStyle(mine ? Radar.onAccent.opacity(0.7) : Radar.textMuted)
                }
            }
            .padding(10)
            .background(mine ? Radar.accent : Radar.surface2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if !mine { Spacer(minLength: 40) }
        }
    }
}
