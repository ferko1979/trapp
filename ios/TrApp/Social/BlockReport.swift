import SwiftUI

// J3 (VEDELEM-ATNEZES-2026-12-06): block + report another player (Apple 1.2, DSA Art. 16).
// Callables (contract vedelem-szerzodes-2026-12-06): blockUser / unblockUser({ targetUid }),
// listBlockedUsers() → { users: [{ uid, username }] },
// reportUser({ targetUid, reason, details?, context? }) → { ok, reportId }.
// After a block the server stops messages, friend requests, captures and pushes between the pair
// and hides them from each other's lists.

/// A player the signed-in user can report or block. `context` → reportUser.context
/// (messageId / conversationId / trapId / captureId).
struct SafetyTarget: Identifiable, Equatable {
    let uid: String
    let username: String
    var context: [String: String] = [:]
    var id: String { uid }
    /// "@name", or "A player" when the server hid the name.
    var displayName: String { username.isEmpty ? T("safety_player_fallback") : "@" + username }
}

enum PlayerSafety {
    static let reasons = ["harassment", "stalking", "inappropriate_name", "inappropriate_photo", "spam", "underage", "other"]
    static let detailsLimit = 1000

    static func block(_ uid: String) async throws {
        try await Backend.call(.blockUser, ["targetUid": uid])
    }

    static func unblock(_ uid: String) async throws {
        try await Backend.call(.unblockUser, ["targetUid": uid])
    }

    static func report(_ t: SafetyTarget, reason: String, details: String) async throws {
        var data: [String: Any] = ["targetUid": t.uid, "reason": reason]
        let text = String(details.trimmingCharacters(in: .whitespacesAndNewlines).prefix(detailsLimit))
        if !text.isEmpty { data["details"] = text }
        let context = t.context.filter { !$0.value.isEmpty }
        if !context.isEmpty { data["context"] = context }
        try await Backend.call(.reportUser, data)
    }

    /// Block with the result as a toast; true on success.
    @MainActor
    static func blockShowingResult(_ t: SafetyTarget) async -> Bool {
        do {
            try await block(t.uid)
            Toaster.shared.show(T("safety_blocked_toast", t.displayName), seconds: 3)
            return true
        } catch {
            Toaster.shared.show(ServerErrorText.of(error), seconds: 4)
            return false
        }
    }
}

extension View {
    /// Report sheet + block confirmation for a player; set `report` / `block` to open them.
    func playerSafety(report: Binding<SafetyTarget?>, block: Binding<SafetyTarget?>,
                      onBlocked: @escaping () -> Void = {}) -> some View {
        modifier(PlayerSafetyModifier(report: report, block: block, onBlocked: onBlocked))
    }
}

struct PlayerSafetyModifier: ViewModifier {
    @Binding var report: SafetyTarget?
    @Binding var block: SafetyTarget?
    let onBlocked: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $report) { t in ReportSheet(target: t, onBlocked: onBlocked) }
            .alert(T("safety_block_confirm_title", block?.displayName ?? T("safety_player_fallback")),
                   isPresented: Binding(get: { block != nil }, set: { if !$0 { block = nil } }),
                   presenting: block) { t in
                Button(T("safety_block"), role: .destructive) {
                    Task {
                        if await PlayerSafety.blockShowingResult(t) { onBlocked() }
                    }
                }
                Button(T("action_cancel"), role: .cancel) {}
            } message: { _ in
                Text(T("safety_block_confirm_msg"))
            }
    }
}

/// "Report player": reason (required), optional details (≤ 1000 chars), optional block.
struct ReportSheet: View {
    let target: SafetyTarget
    var onBlocked: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var reason: String?
    @State private var details = ""
    @State private var alsoBlock = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if !target.username.isEmpty {
                    Section {
                        Text(verbatim: "@\(target.username)").font(.headline).foregroundStyle(Radar.text)
                    }
                    .listRowBackground(Radar.surface)
                }
                Section {
                    Picker(T("safety_report_reason"), selection: $reason) {
                        ForEach(PlayerSafety.reasons, id: \.self) { r in
                            Text(T("safety_reason_" + r)).tag(Optional(r))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text(T("safety_report_reason")) }
                .listRowBackground(Radar.surface)
                Section {
                    TextField(T("safety_report_details_hint"), text: $details, axis: .vertical)
                        .lineLimit(3...6)
                        .onChange(of: details) { _, v in
                            if v.count > PlayerSafety.detailsLimit { details = String(v.prefix(PlayerSafety.detailsLimit)) }
                        }
                    Toggle(T("ios_report_also_block"), isOn: $alsoBlock).tint(Radar.accent)
                }
                .listRowBackground(Radar.surface)
                if let error {
                    Section { Text(error).font(.footnote).foregroundStyle(Radar.trapSoft) }
                        .listRowBackground(Radar.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .radarBackground()
            .navigationTitle(T("safety_report_title", target.displayName))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(T("action_cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("safety_report_send")) { Task { await submit() } }
                        .disabled(reason == nil || busy)
                }
            }
            .overlay { if busy { ProgressView().tint(Radar.accent) } }
        }
    }

    private func submit() async {
        guard let reason else { return }
        error = nil
        busy = true
        defer { busy = false }
        do {
            try await PlayerSafety.report(target, reason: reason, details: details)
            var blocked = false
            if alsoBlock {
                blocked = (try? await PlayerSafety.block(target.uid)) != nil
                if blocked { onBlocked() }
            }
            Toaster.shared.show(blocked ? T("safety_blocked_toast", target.displayName) : T("safety_report_sent"), seconds: 3)
            dismiss()
        } catch {
            self.error = ServerErrorText.of(error)
        }
    }
}

/// Profile → "Blocked players": listBlockedUsers + unblock.
struct BlockedUsersView: View {
    private enum LoadState { case loading, loaded([SafetyTarget]), error(String) }
    @State private var state: LoadState = .loading
    @State private var busyUid: String?

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView().tint(Radar.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .error(let msg):
                Text(msg).foregroundStyle(Radar.textSec).multilineTextAlignment(.center).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let users) where users.isEmpty:
                Text(T("safety_blocked_empty")).foregroundStyle(Radar.textSec).multilineTextAlignment(.center).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let users):
                List {
                    ForEach(users) { u in
                        HStack {
                            Text(verbatim: u.username.isEmpty ? "—" : "@\(u.username)").foregroundStyle(Radar.text)
                            Spacer()
                            Button(T("safety_unblock")) { Task { await unblock(u) } }
                                .buttonStyle(.borderless)
                                .foregroundStyle(Radar.accent)
                                .disabled(busyUid != nil)
                        }
                        .listRowBackground(Radar.surface)
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .radarBackground()
        .navigationTitle(T("safety_blocked_title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            let r = try await Backend.call(.listBlockedUsers)
            let users = r.list("users").compactMap { m -> SafetyTarget? in
                guard let uid = m.str("uid"), !uid.isEmpty else { return nil }
                return SafetyTarget(uid: uid, username: m.string("username"))
            }
            state = .loaded(users)
        } catch {
            state = .error(ServerErrorText.of(error))
        }
    }

    private func unblock(_ u: SafetyTarget) async {
        busyUid = u.uid
        defer { busyUid = nil }
        do {
            try await PlayerSafety.unblock(u.uid)
            Toaster.shared.show(T("safety_unblocked_toast", u.displayName), seconds: 3)
            if case .loaded(let users) = state { state = .loaded(users.filter { $0.uid != u.uid }) }
        } catch {
            Toaster.shared.show(ServerErrorText.of(error), seconds: 4)
        }
    }
}
