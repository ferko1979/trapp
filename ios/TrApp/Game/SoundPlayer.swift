import AVFoundation

/// Trap sound effects (Android GameActivity.playSound): file "sfx_<key>.wav" in Resources/Sounds,
/// silently skipped when missing. Respects the "Sound_Enabled" setting (same key as Android) and
/// the silent switch (ambient session, mixes with the player's music).
@MainActor
final class SoundPlayer {
    static let shared = SoundPlayer()
    static let enabledKey = "Sound_Enabled"

    private var player: AVAudioPlayer?

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    func playTrapped(soundKey: String, effectKind: String) {
        let key = soundKey.isEmpty
            ? (effectKind == "timeout" ? "trapped_timeout" : effectKind == "laughter" ? "trapped_laughter" : "trapped")
            : soundKey
        play(key)
    }

    func play(_ key: String) {
        guard isEnabled else { return }
        let name = "sfx_" + key.lowercased().replacingOccurrences(of: "[^a-z0-9_]", with: "_", options: .regularExpression)
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav") else { return }
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
    }
}
