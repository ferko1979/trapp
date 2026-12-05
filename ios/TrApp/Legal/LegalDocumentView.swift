import SwiftUI

/// Read-only legal document (Android LegalDocumentActivity). `onLoaded` reports the shown version,
/// so the registration form can log exactly what the player saw.
struct LegalDocumentView: View {
    let doc: String
    var onLoaded: ((Int64) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var state: LoadState = .loading

    enum LoadState { case loading, failed, loaded(LegalDocument) }

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .loading:
                    ProgressView().tint(Radar.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed:
                    VStack(spacing: 16) {
                        Text("📡").font(.system(size: 44))
                        Text(T("legal_load_failed")).foregroundStyle(Radar.textSec).multilineTextAlignment(.center)
                        Button(T("action_retry")) { Task { await load() } }.buttonStyle(RadarButtonStyle())
                    }
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded(let d):
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if d.version > 0 {
                                Text(d.effectiveDate.isEmpty ? T("legal_gate_version", Int(d.version))
                                                             : T("legal_gate_version_date", Int(d.version), d.effectiveDate))
                                    .font(.caption).foregroundStyle(Radar.textMuted)
                            }
                            if d.exists && !d.content.isEmpty {
                                LegalMarkdown(content: d.content)
                            } else {
                                Text(T("legal_not_available")).foregroundStyle(Radar.textSec)
                            }
                        }
                        .padding(20)
                    }
                }
            }
            .radarBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(T("action_close")) { dismiss() } } }
            .environment(\.layoutDirection, L10n.shared.isRTL ? .rightToLeft : .leftToRight)
        }
        .task { await load() }
    }

    private var title: String {
        if case .loaded(let d) = state, !d.title.isEmpty { return d.title }
        return LegalDocumentView.fallbackTitle(doc)
    }

    static func fallbackTitle(_ doc: String) -> String {
        switch doc {
        case LegalGate.docPrivacy: return T("legal_privacy_policy")
        case LegalGate.docPurchase: return T("legal_purchase_policy")
        default: return T("legal_terms_of_use")
        }
    }

    private func load() async {
        state = .loading
        do {
            let d = try await LegalDocument.fetch(doc)
            state = .loaded(d)
            if d.version > 0 { onLoaded?(d.version) }
        } catch {
            state = .failed
        }
    }
}

/// Minimal Markdown renderer for the admin-written legal texts: headings (#…), bullet lists,
/// paragraphs, and inline **bold** / *italic* / [links](…) via AttributedString.
struct LegalMarkdown: View {
    let content: String

    private enum Block: Hashable { case heading(Int, String), bullet(String), paragraph(String) }

    private var blocks: [Block] {
        var out: [Block] = []
        var para: [String] = []
        func flush() { if !para.isEmpty { out.append(.paragraph(para.joined(separator: " "))); para = [] } }
        for raw in content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                flush()
                let level = line.prefix(while: { $0 == "#" }).count
                out.append(.heading(level, line.dropFirst(level).trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flush(); out.append(.bullet(String(line.dropFirst(2))))
            } else {
                para.append(line)
            }
        }
        flush()
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let text):
                    Text(inline(text)).font(level <= 1 ? .title3.bold() : .headline).foregroundStyle(Radar.text)
                        .padding(.top, 6)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(Radar.accent)
                        Text(inline(text)).foregroundStyle(Radar.text)
                    }
                    .font(.subheadline)
                case .paragraph(let text):
                    Text(inline(text)).font(.subheadline).foregroundStyle(Radar.text)
                }
            }
        }
        .tint(Radar.accent)
        .textSelection(.enabled)
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}
