import SwiftUI
import FirebaseAuth

/// PT2 guided first 5 minutes + the PT3 switch (2026-12-22, port of Android OnboardingIntro.kt).
/// Both switches live in game_settings/global and are off by default. The server decides who sees the
/// intro (`getMyOnboarding.showIntro`) and gives the one-time short practice times itself; the client
/// only shows the three bubbles.
@MainActor
final class OnboardingModel: ObservableObject {
    static let shared = OnboardingModel()

    struct Step { let emoji: String; let title: String; let body: String }
    static let steps = [
        Step(emoji: "🪤", title: "onb_s1_title", body: "onb_s1_body"),
        Step(emoji: "👀", title: "onb_s2_title", body: "onb_s2_body"),
        Step(emoji: "🛠️", title: "onb_s3_title", body: "onb_s3_body"),
    ]

    /// Index of the bubble on the screen, nil = nothing.
    @Published private(set) var step: Int?
    /// Seconds of the one-time short placement / disarm; 0 = none left.
    @Published private(set) var practicePlacement = 0
    @Published private(set) var practiceDisarm = 0
    /// game_settings onboarding.enabled
    @Published private(set) var enabled = false
    /// game_settings backgroundPlacement.enabled: placing / disarming goes on with a locked screen.
    @Published private(set) var backgroundHold = false

    /// Opened from the profile: nothing is saved at the end.
    private var replaying = false
    private var loadedUid: String?

    /// getPublicGameSettings → settings (Session.checkAppVersion); missing → off.
    func configure(_ settings: [String: Any]) {
        enabled = settings.map("onboarding")?.bool("enabled") ?? false
        backgroundHold = settings.map("backgroundPlacement")?.bool("enabled") ?? false
    }

    /// Once per signed-in player. Any failure = no intro.
    func load() async {
        guard enabled, let uid = Auth.auth().currentUser?.uid, loadedUid != uid else { return }
        loadedUid = uid
        step = nil; replaying = false; practicePlacement = 0; practiceDisarm = 0
        guard let r = try? await Backend.call(.getMyOnboarding), loadedUid == uid else { return }
        practicePlacement = r.int("practicePlacementSeconds") ?? 0
        practiceDisarm = r.int("practiceDisarmSeconds") ?? 0
        if r.bool("showIntro"), step == nil { step = 0 }
    }

    func replay() { replaying = true; step = 0 }

    func next() {
        guard let current = step else { return }
        if current + 1 < Self.steps.count { step = current + 1 } else { end("done") }
    }

    func skip() { end("skipped") }

    func practicePlacementDone() { practicePlacement = 0 }
    func practiceDisarmDone() { practiceDisarm = 0 }

    /// Length of the short practice announced in the current bubble (0 = nothing to say).
    var quickSeconds: Int {
        switch step {
        case 0: return practicePlacement
        case 2: return practiceDisarm
        default: return 0
        }
    }

    private func end(_ status: String) {
        if !replaying { Backend.fire(.saveMyOnboarding, ["status": status]) }
        step = nil; replaying = false
    }
}

/// Not a modal: the map and the bottom bar stay usable while it is open.
struct IntroBubble: View {
    @ObservedObject private var intro = OnboardingModel.shared

    var body: some View {
        if let index = intro.step, OnboardingModel.steps.indices.contains(index) {
            let step = OnboardingModel.steps[index]
            let last = index + 1 == OnboardingModel.steps.count
            RadarCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(step.emoji) \(T(step.title))").font(.headline).foregroundStyle(Radar.text)
                        Spacer(minLength: 8)
                        Text(verbatim: "\(index + 1) / \(OnboardingModel.steps.count)")
                            .font(.caption.monospacedDigit()).foregroundStyle(Radar.textMuted)
                    }
                    Text(T(step.body)).font(.subheadline).foregroundStyle(Radar.textSec)
                        .fixedSize(horizontal: false, vertical: true)
                    if intro.quickSeconds > 0 {
                        Text("⏱ " + T("onb_quick", clockText(intro.quickSeconds)))
                            .font(.footnote).foregroundStyle(Radar.gold)
                    }
                    HStack {
                        if !last {
                            Button(T("onb_skip")) { intro.skip() }.buttonStyle(RadarOutlineButtonStyle())
                        }
                        Button(T(last ? "onb_start" : "onb_next")) { intro.next() }.buttonStyle(RadarButtonStyle())
                    }
                }
            }
        }
    }
}

/// "You can lock the screen" under a running countdown, only when it really goes on in the background.
struct HoldLockHint: View {
    @EnvironmentObject private var game: GameViewModel
    var body: some View {
        if game.holdInBackground {
            Text("🔒 " + T("hold_lock_ok")).font(.caption).foregroundStyle(Radar.textSec)
                .multilineTextAlignment(.center)
        }
    }
}
