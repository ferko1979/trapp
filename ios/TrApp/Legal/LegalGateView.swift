import SwiftUI

/// Full-screen re-acceptance of updated legal documents (Android LegalGateActivity):
/// one document at a time, accept unlocks after scrolling to the end, decline = sign out.
struct LegalGateView: View {
    @EnvironmentObject private var gate: LegalGate
    @EnvironmentObject private var session: Session
    @State private var total = 0
    @State private var doc: LegalDocument?
    @State private var docFailed = false
    @State private var reachedEnd = false
    @State private var sending = false
    @State private var askDecline = false

    private var current: LegalGate.Pending? { gate.pending.first }

    var body: some View {
        VStack(spacing: 0) {
            if let current {
                header(current)
                content
                if doc != nil && !docFailed { footer(current) }
            }
        }
        .radarBackground()
        .environment(\.layoutDirection, L10n.shared.isRTL ? .rightToLeft : .leftToRight)
        .task(id: current?.id) { await loadDoc() }
        .onAppear { total = max(total, gate.pending.count) }
        .onChange(of: gate.pending.count) { _, n in total = max(total, n) }
        .alert(T("legal_gate_decline_title"), isPresented: $askDecline) {
            Button(T("action_decline_logout"), role: .destructive) { session.signOut() }
            Button(T("action_cancel"), role: .cancel) {}
        } message: { Text(T("legal_gate_decline_msg")) }
    }

    private func header(_ p: LegalGate.Pending) -> some View {
        let version = Int(max(doc?.version ?? 0, p.version))
        let date = (doc?.effectiveDate).flatMap { $0.isEmpty ? nil : $0 } ?? p.effectiveDate
        let versionLine = date.isEmpty ? T("legal_gate_version", version) : T("legal_gate_version_date", version, date)
        let step = max(1, total - gate.pending.count + 1)
        let subtitle = total > 1 ? T("legal_gate_step", step, total) + " · " + versionLine : versionLine
        let title = (doc?.title).flatMap { $0.isEmpty ? nil : $0 } ?? LegalDocumentView.fallbackTitle(p.doc)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.bold()).foregroundStyle(Radar.text)
            Text(subtitle).font(.footnote).foregroundStyle(Radar.textSec)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 10)
    }

    @ViewBuilder private var content: some View {
        if docFailed {
            VStack(spacing: 14) {
                Text("📡").font(.system(size: 44))
                Text(T("legal_load_failed")).foregroundStyle(Radar.textSec).multilineTextAlignment(.center)
                Button(T("action_retry")) { Task { await loadDoc() } }.buttonStyle(RadarButtonStyle())
                Button(T("action_later")) { gate.pending = [] }.foregroundStyle(Radar.textSec)
            }
            .padding(24).frame(maxHeight: .infinity)
        } else if let doc {
            ScrollView {
                // Lazy, so the end marker only "appears" once the player really scrolled down.
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text(T("legal_gate_intro")).font(.subheadline).foregroundStyle(Radar.text)
                    if doc.exists && !doc.content.isEmpty {
                        LegalMarkdown(content: doc.content)
                    } else {
                        Text(T("legal_not_available")).foregroundStyle(Radar.textSec)
                    }
                    Color.clear.frame(height: 1).onAppear { reachedEnd = true }
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
        } else {
            ProgressView().tint(Radar.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func footer(_ p: LegalGate.Pending) -> some View {
        VStack(spacing: 6) {
            if !reachedEnd {
                Text(T("legal_gate_scroll_hint")).font(.caption).foregroundStyle(Radar.textMuted)
            }
            Button(T("legal_gate_accept")) { Task { await accept(p) } }
                .buttonStyle(RadarButtonStyle()).disabled(!reachedEnd || sending)
            Button(T("legal_gate_decline")) { askDecline = true }
                .font(.footnote).foregroundStyle(Radar.textSec).disabled(sending)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(Radar.surface)
    }

    private func loadDoc() async {
        guard let current else { return }
        doc = nil; docFailed = false; reachedEnd = false
        do { doc = try await LegalDocument.fetch(current.doc) } catch { docFailed = true }
    }

    private func accept(_ p: LegalGate.Pending) async {
        guard !sending else { return }
        sending = true; defer { sending = false }
        // The text on screen may already be newer than the status said; accept what was shown.
        let version = max(doc?.version ?? 0, p.version)
        do {
            try await gate.accept([p.doc: version], source: "gate")
        } catch {
            if LegalGate.isOutdatedError(error) {
                await gate.check(force: true)   // a newer version was published meanwhile
            } else {
                Toaster.shared.show(T("legal_gate_accept_failed"), seconds: 4)
            }
        }
    }
}
