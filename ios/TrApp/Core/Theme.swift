import SwiftUI

/// Dark-first "radar" palette — same values as Android `ui/theme/Radar.kt`.
enum Radar {
    static let bg = Color(hex: 0x070E1A)
    static let surface = Color(hex: 0x0E1828)
    static let surface2 = Color(hex: 0x15233A)
    static let line = Color(hex: 0x22385A)
    static let text = Color(hex: 0xEAF1FA)
    static let textSec = Color(hex: 0xA7B7CC)
    static let textMuted = Color(hex: 0x7D91AB)
    static let accent = Color(hex: 0x38D3F2)
    static let onAccent = Color(hex: 0x04121C)
    static let accentDeep = Color(hex: 0x0B6C86)
    static let trap = Color(hex: 0xFF4F62)
    static let trapSoft = Color(hex: 0xFF8A97)
    static let gold = Color(hex: 0xFFB648)
    static let onGold = Color(hex: 0x1A1204)
    static let safe = Color(hex: 0x3EE08F)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

/// Primary filled button (Android RadarButton).
struct RadarButtonStyle: ButtonStyle {
    var color: Color = Radar.accent
    var textColor: Color = Radar.onAccent
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(textColor)
            .background(color.opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Outlined secondary button.
struct RadarOutlineButtonStyle: ButtonStyle {
    var color: Color = Radar.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 46)
            .foregroundStyle(color)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(color.opacity(0.7), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Text field look used across the auth / profile forms.
struct RadarFieldModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .foregroundStyle(Radar.text)
            .background(Radar.surface2)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Radar.line, lineWidth: 1))
    }
}

extension View {
    func radarField() -> some View { modifier(RadarFieldModifier()) }

    /// Full-screen dark background used by every screen.
    func radarBackground() -> some View {
        background(Radar.bg.ignoresSafeArea())
    }
}

/// Card container (Android RadarCard).
struct RadarCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Radar.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Radar.line, lineWidth: 1))
    }
}

/// Small transient message at the bottom (Android Toast).
@MainActor
final class Toaster: ObservableObject {
    static let shared = Toaster()
    @Published var message: String?
    private var task: Task<Void, Never>?

    func show(_ text: String, seconds: Double = 2.5) {
        message = text
        task?.cancel()
        task = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { message = nil }
        }
    }
}

struct ToastOverlay: ViewModifier {
    @ObservedObject var toaster = Toaster.shared
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let msg = toaster.message {
                Text(msg)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Radar.text)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Radar.surface2.opacity(0.97))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Radar.line))
                    .padding(.bottom, 90).padding(.horizontal, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toaster.message)
    }
}

extension View {
    func toastHost() -> some View { modifier(ToastOverlay()) }
}
