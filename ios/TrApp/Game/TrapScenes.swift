import SwiftUI
import AVFoundation
import UIKit

// Trap pictures and short scene clips (CSAPDA-UJRATERVEZES-2026-12-21, "közös szerződés").
//
// `trap_definitions/{id}.assets` (optional, every field may be missing):
//   { v, icon, marker, scenes: { placed_owner, caught_owner, caught_victim, disarmed_self, disarmed_owner } }
// each scene `{ img?, video? }` (public https URLs). A video plays muted, looping, aspect-fill; when
// it cannot load, the image is shown; with neither the screen keeps its current look. The caption
// always comes from the app (there is no text on the pictures).

/// The five moments that can have a picture / clip.
enum TrapScene: String {
    case placedOwner = "placed_owner"       // own trap placed
    case caughtOwner = "caught_owner"       // someone walked into my trap ("trap_captured" push)
    case caughtVictim = "caught_victim"     // I walked into a trap
    case disarmedSelf = "disarmed_self"     // I disarmed a trap
    case disarmedOwner = "disarmed_owner"   // someone disarmed my trap ("trap_disarmed" push)
}

struct TrapSceneMedia: Equatable {
    let img: URL?
    let video: URL?
    var isEmpty: Bool { img == nil && video == nil }
}

/// Parsed `assets` map of a trap definition.
struct TrapAssets: Equatable {
    let version: Int
    let icon: URL?
    let marker: URL?
    let scenes: [String: TrapSceneMedia]

    init?(_ m: [String: Any]?) {
        guard let m else { return nil }
        version = m.int("v") ?? 0
        icon = Self.url(m.str("icon"))
        marker = Self.url(m.str("marker"))
        var out: [String: TrapSceneMedia] = [:]
        for (key, value) in m.map("scenes") ?? [:] {
            guard let s = value as? [String: Any] else { continue }
            let media = TrapSceneMedia(img: Self.url(s.str("img")), video: Self.url(s.str("video")))
            if !media.isEmpty { out[key] = media }
        }
        scenes = out
        if icon == nil && marker == nil && scenes.isEmpty { return nil }
    }

    func scene(_ s: TrapScene) -> TrapSceneMedia? { scenes[s.rawValue] }

    /// Only public https URLs are used (the Storage download links).
    private static func url(_ s: String?) -> URL? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
              let u = URL(string: s), u.scheme?.lowercased() == "https" else { return nil }
        return u
    }
}

/// Trap assets by trap type id. Filled from getMyTrapInventory (every bag load) and, only when a
/// scene of a trap type that is not in the bag is needed, once from listTrapDefinitions.
@MainActor
final class TrapAssetStore: ObservableObject {
    static let shared = TrapAssetStore()

    @Published private(set) var byType: [String: TrapAssets] = [:]

    private var catalogLoaded = false
    private var catalogTask: Task<Void, Never>?
    private var catalogFailedAt: Date?

    /// Rows of getMyTrapInventory / listTrapDefinitions: `assets` per row (key: trapTypeId or id).
    func ingest(_ rows: [[String: Any]]) {
        var next = byType
        for r in rows {
            let id = r.str("trapTypeId") ?? r.str("id") ?? ""
            guard !id.isEmpty else { continue }
            if let a = TrapAssets(r.map("assets")) { next[id] = a } else { next.removeValue(forKey: id) }
        }
        if next != byType { byType = next }
    }

    func assets(for trapTypeId: String) -> TrapAssets? { byType[trapTypeId] }

    func scene(_ s: TrapScene, for trapTypeId: String) -> TrapSceneMedia? {
        guard !trapTypeId.isEmpty else { return nil }
        return byType[trapTypeId]?.scene(s)
    }

    /// Loads the whole catalog once when `trapTypeId` is unknown (e.g. another player's trap type).
    /// Errors are silent (old backend, offline): the screens keep their current look; retried after 60 s.
    func ensureCatalog(for trapTypeId: String) async {
        guard !trapTypeId.isEmpty, trapTypeId != Decoys.type, byType[trapTypeId] == nil, !catalogLoaded else { return }
        if let failed = catalogFailedAt, Date().timeIntervalSince(failed) < 60 { return }
        if let running = catalogTask { await running.value; return }
        let task = Task { @MainActor in
            do {
                let r = try await Backend.call(.listTrapDefinitions, ["lang": L10n.shared.apiLang], timeout: 20)
                let rows = r.list("trapDefinitions")
                self.ingest(rows.isEmpty ? r.list("items") : rows)
                self.catalogLoaded = true
            } catch {
                self.catalogFailedAt = Date()
            }
            self.catalogTask = nil
        }
        catalogTask = task
        await task.value
    }
}

// MARK: - Views

/// Rounded square card with the scene clip / picture of a trap type, or `fallback` when the trap
/// type has no such scene (then the screen looks exactly as before).
struct TrapSceneView<Fallback: View>: View {
    let trapTypeId: String
    let scene: TrapScene
    let size: CGFloat
    let fallback: () -> Fallback

    @ObservedObject private var store = TrapAssetStore.shared
    @State private var videoFailed = false

    /// Explicit init: the private wrapped properties would make the memberwise one file-private.
    init(trapTypeId: String, scene: TrapScene, size: CGFloat = 220, @ViewBuilder fallback: @escaping () -> Fallback) {
        self.trapTypeId = trapTypeId
        self.scene = scene
        self.size = size
        self.fallback = fallback
    }

    var body: some View {
        content
            .task(id: trapTypeId) { await store.ensureCatalog(for: trapTypeId) }
    }

    @ViewBuilder private var content: some View {
        if let media = store.scene(scene, for: trapTypeId) {
            ZStack {
                Radar.surface2
                if let video = media.video, !videoFailed {
                    LoopingVideoView(url: video) { videoFailed = true }
                } else if let img = media.img {
                    AsyncImage(url: img) { phase in
                        switch phase {
                        case .success(let image): image.resizable().scaledToFill()
                        case .failure: fallback()
                        default: ProgressView().tint(Radar.accent)
                        }
                    }
                } else {
                    fallback()
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.12, style: .continuous).stroke(Radar.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
            .accessibilityHidden(true)
        } else {
            fallback()
        }
    }
}

/// Trap icon: `assets.icon` when the definition has one, otherwise the emoji (current look).
struct TrapIconView: View {
    let iconUrl: URL?
    let emoji: String
    var size: CGFloat = 40

    var body: some View {
        if let iconUrl {
            AsyncImage(url: iconUrl) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFit()
                case .failure: emojiText
                default: ProgressView().tint(Radar.accent)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
        } else {
            emojiText
        }
    }

    private var emojiText: some View { Text(emoji).font(.system(size: size * 0.8)) }
}

/// A scene shown on its own (placement done, "your trap was disarmed"); GameViewModel.sceneEvent → TrapSceneOverlay.
struct TrapSceneEvent: Identifiable, Equatable {
    let id = UUID()
    let scene: TrapScene
    let trapTypeId: String
    let title: String
    var subtitle: String = ""
    /// PT6: shown when there is no picture.
    var fallbackEmoji: String = ""
}

/// Centered scene card over the map (a layer of GameMapView's ZStack, not a sheet, so it never
/// collides with the bag / home-base / victory sheets; it simply waits under them).
struct TrapSceneOverlay: View {
    let event: TrapSceneEvent
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
                .onTapGesture(perform: onClose)
            VStack(spacing: 16) {
                TrapSceneView(trapTypeId: event.trapTypeId, scene: event.scene, size: 240) {
                    if !event.fallbackEmoji.isEmpty { Text(event.fallbackEmoji).font(.system(size: 110)) }
                }
                Text(event.title).font(.title2.bold()).foregroundStyle(Radar.safe).multilineTextAlignment(.center)
                if !event.subtitle.isEmpty {
                    Text(event.subtitle).font(.headline).foregroundStyle(Radar.text).multilineTextAlignment(.center)
                }
                Button(T("action_close"), action: onClose).buttonStyle(RadarButtonStyle())
            }
            .padding(24)
            .frame(maxWidth: 340)
            .background(Radar.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Radar.line, lineWidth: 1))
            .padding(24)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.95)))
    }
}

// MARK: - Looping muted video (AVQueuePlayer + AVPlayerLooper)

struct LoopingVideoView: UIViewRepresentable {
    let url: URL
    var onFailure: () -> Void = {}

    func makeUIView(context: Context) -> LoopingPlayerUIView {
        LoopingPlayerUIView(url: url, onFailure: onFailure)
    }

    func updateUIView(_ uiView: LoopingPlayerUIView, context: Context) {}

    static func dismantleUIView(_ uiView: LoopingPlayerUIView, coordinator: ()) {
        uiView.stop()
    }
}

final class LoopingPlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private var statusObservation: NSKeyValueObservation?

    init(url: URL, onFailure: @escaping () -> Void) {
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        // Same session as the sound effects: never stops the player's music, follows the silent switch.
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers)
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        if let playerLayer = layer as? AVPlayerLayer {
            playerLayer.player = player
            playerLayer.videoGravity = .resizeAspectFill
        }
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        self.looper = looper
        statusObservation = looper.observe(\.status, options: [.initial, .new]) { observed, _ in
            guard observed.status == .failed else { return }
            DispatchQueue.main.async { onFailure() }
        }
        player.play()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func stop() {
        statusObservation?.invalidate()
        statusObservation = nil
        looper?.disableLooping()
        looper = nil
        player.pause()
        player.removeAllItems()
    }
}
