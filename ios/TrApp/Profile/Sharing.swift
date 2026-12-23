import SwiftUI
import UIKit
import FirebaseAuth

/// PT8 (2026-12-22): share a moment as a square card + a playtrapp.com link (functions/src/sharing.ts,
/// docs/PT8-MEGOSZTAS-2026-12-22.md). Off by default (game_settings/global.sharing.enabled): no button anywhere.
/// The card is drawn on the phone. Never on it, in the link or in the text: place, coordinates, exact time,
/// or another player's name.
struct ShareItem {
    enum Kind: String { case caught = "catch", award, season, week, invite }
    let kind: Kind, emoji: String
    var image: URL?
    let headline: String
    var detail: String?
    let message: String
}

@MainActor
final class ShareModel: ObservableObject {
    static let shared = ShareModel()
    struct Info { let uid: String, events: Set<String>, baseUrl: String, code: String, name: String }

    static let nameKey = "share_show_name"
    @Published private(set) var info: Info?
    private var askedAt = Date.distantPast
    private var askedUid = ""

    /// At most one question per 10 minutes and player; an error or an old server = no buttons.
    func load() async {
        guard let uid = Auth.auth().currentUser?.uid else { info = nil; return }
        guard askedUid != uid || Date().timeIntervalSince(askedAt) > 600 else { return }
        askedUid = uid
        askedAt = Date()
        // Own task: closing the screen meanwhile must not cancel the question for the next 10 minutes.
        await Task { @MainActor in
            guard let r = try? await Backend.call(.getShareInfo), r.bool("enabled"), !r.string("code").isEmpty,
                  let url = URL(string: r.string("baseUrl")), url.scheme == "https",
                  ["playtrapp.com", "www.playtrapp.com"].contains(url.host ?? "")
            else { self.info = nil; return }
            let events = r.map("events") ?? [:]
            self.info = Info(uid: uid, events: Set(events.keys.filter { events.bool($0) }), baseUrl: r.string("baseUrl"),
                             code: r.string("code"), name: r.string("name"))
        }.value
    }

    func info(for kind: ShareItem.Kind) -> Info? {
        guard let info, info.events.contains(kind.rawValue), info.uid == Auth.auth().currentUser?.uid else { return nil }
        return info
    }

    static func link(_ info: Info, _ kind: ShareItem.Kind) -> String {
        let l = L10n.shared.language
        return "\(info.baseUrl)?ref=\(info.code)&s=\(kind.rawValue)&l=\(l == "en-US" ? l : L10n.shared.apiLang)"
    }

    static func text(_ info: Info, _ item: ShareItem) -> String {
        "\(item.message) \(T("share_cta"))\n\(link(info, item.kind))"
    }

    static func picture(_ url: URL?) async -> UIImage? {
        guard let url, let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 6))
        else { return nil }
        return UIImage(data: data)
    }

    /// 1080 × 1080 pixels.
    static func render(_ item: ShareItem, picture: UIImage?, code: String, name: String) -> UIImage? {
        let r = ImageRenderer(content: ShareCardView(item: item, picture: picture, code: code, name: name))
        r.scale = 3
        r.isOpaque = true
        return r.uiImage
    }
}

/// The square card, 360 pt (× 3 = 1080 px); same layout as Android `Sharing.card` and webapp `drawCard`.
private struct ShareCardView: View {
    let item: ShareItem, picture: UIImage?, code: String, name: String

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(hex: 0x0D2B4A), Color(hex: 0x070E1A)], startPoint: .top, endPoint: .bottom)
            ForEach([230, 340, 450, 560], id: \.self) { r in
                Circle().stroke(Radar.accent.opacity(0.16), lineWidth: 1)
                    .frame(width: CGFloat(r) * 2 / 3, height: CGFloat(r) * 2 / 3)
                    .position(x: 180, y: 130)
            }
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    if let icon = UIImage(named: "AppIcon") {
                        Image(uiImage: icon).resizable().frame(width: 24, height: 24).clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    Text(verbatim: "PLAYTRAPP").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                }
                .frame(height: 24).padding(.top, 17)
                Group {
                    if let picture {
                        Image(uiImage: picture).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 13))
                    } else {
                        Text(item.emoji).font(.system(size: 87))
                    }
                }
                .frame(width: 133, height: 133).padding(.top, 16)
                VStack(spacing: 2) {
                    Text(item.headline).font(.system(size: 27, weight: .bold)).foregroundStyle(Radar.gold)
                        .lineLimit(2).minimumScaleFactor(0.5)
                    if let detail = item.detail {
                        Text(detail).font(.system(size: 13, weight: .bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    if !name.isEmpty {
                        Text(name).font(.system(size: 13)).foregroundStyle(Radar.accent).lineLimit(1).minimumScaleFactor(0.6)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 23).padding(.top, 6)
                .frame(height: 104, alignment: .top)
                Spacer(minLength: 0)
                VStack(spacing: 4) {
                    Text(verbatim: "\(T("share_cta"))  playtrapp.com").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    Text(verbatim: "\(T("ref_code_hint")): \(code)").font(.system(size: 12)).foregroundStyle(Radar.accent)
                }
                .lineLimit(1).minimumScaleFactor(0.5)
                .padding(.horizontal, 12)
                .frame(width: 360, height: 60)
                .background(Radar.accent.opacity(0.14))
            }
        }
        .frame(width: 360, height: 360)
        .clipped()
        .environment(\.layoutDirection, L10n.shared.isRTL ? .rightToLeft : .leftToRight)
    }
}

/// "Share" button of an event; draws nothing while sharing (or this event) is switched off.
struct ShareButton: View {
    let item: ShareItem
    var label: String?
    @ObservedObject private var model = ShareModel.shared
    @State private var open = false

    var body: some View {
        // The empty view keeps the `.task` alive while there is no button yet.
        ZStack {
            Color.clear.frame(width: 0, height: 0)
            if let info = model.info(for: item.kind) {
                Button { open = true } label: {
                    Label(label ?? T("share_action"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderless).tint(Radar.accent)
                .sheet(isPresented: $open) { ShareSheet(info: info, item: item) }
            }
        }
        .task { await model.load() }
    }
}

private struct ShareSheet: View {
    let info: ShareModel.Info, item: ShareItem
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ShareModel.nameKey) private var withName = true
    @State private var picture: UIImage?
    @State private var card: UIImage?
    @State private var ready = false
    @State private var sending = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Group {
                    if let card { Image(uiImage: card).resizable().scaledToFit() }
                    else if ready { Text(item.emoji).font(.system(size: 72)) }
                    else { ProgressView().tint(Radar.accent) }
                }
                .frame(maxWidth: 360).aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                if !info.name.isEmpty {
                    Toggle(T("share_show_name"), isOn: $withName).tint(Radar.accent).foregroundStyle(Radar.text)
                }
                Text(T("share_privacy")).font(.caption).foregroundStyle(Radar.textMuted).multilineTextAlignment(.center)
                Button(T("share_action")) { sending = true }.buttonStyle(RadarButtonStyle()).disabled(!ready)
                Button(T("share_copy_link")) {
                    UIPasteboard.general.string = ShareModel.link(info, item.kind)
                    Toaster.shared.show(T("prof_copied"))
                    Backend.fire(.recordShare, ["kind": item.kind.rawValue])
                }
                .buttonStyle(RadarOutlineButtonStyle())
                Button(T("action_close")) { dismiss() }.foregroundStyle(Radar.textSec)
            }
            .padding(20)
        }
        .radarBackground()
        .task {
            picture = await ShareModel.picture(item.image)
            ready = true
            draw()
        }
        .onChange(of: withName) { _, _ in if ready { draw() } }
        .sheet(isPresented: $sending) {
            ActivityView(items: (card.map { [$0 as Any] } ?? []) + [ShareModel.text(info, item) as Any]) { done in
                if done { Backend.fire(.recordShare, ["kind": item.kind.rawValue]) }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func draw() {
        card = ShareModel.render(item, picture: picture, code: info.code, name: withName ? info.name : "")
    }
}

/// The phone's own share sheet (picture + text together; `ShareLink` takes only one kind of item).
private struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    let onDone: (Bool) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let c = UIActivityViewController(activityItems: items, applicationActivities: nil)
        c.completionWithItemsHandler = { _, completed, _, _ in onDone(completed) }
        return c
    }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
