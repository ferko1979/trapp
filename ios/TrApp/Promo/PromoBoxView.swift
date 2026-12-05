import SwiftUI

/// Top slide-in card for the in-game promo (Android PromoBox): image, category, title, body,
/// CTA button, × and a 12 s auto-hide bar. Placed over the map (GameMapView).
struct PromoBoxHost: View {
    @ObservedObject private var manager = PromoManager.shared

    var body: some View {
        ZStack(alignment: .top) {
            if let p = manager.box {
                PromoBoxCard(promo: p,
                             onTap: { manager.boxTapped(p) },
                             onClose: { manager.boxDismissed(p) })
                    .id(p.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: 560)          // iPad: card stays phone-sized, centred
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .animation(.spring(duration: 0.35), value: manager.box?.id)
    }
}

private struct PromoBoxCard: View {
    let promo: PromoManager.Promo
    let onTap: () -> Void
    let onClose: () -> Void

    private static let autoHide: Double = 12
    @State private var remaining = PromoBoxCard.autoHide

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                if let url = URL(string: promo.imageUrl), !promo.imageUrl.isEmpty {
                    AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Radar.surface2 }
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 4) {
                    NewsCategoryChip(category: promo.category)
                    if !promo.title.isEmpty {
                        Text(promo.title).font(.subheadline.bold()).foregroundStyle(Radar.text).lineLimit(2)
                    }
                    if !promo.body.isEmpty {
                        Text(promo.body).font(.caption).foregroundStyle(Radar.textSec).lineLimit(3)
                    }
                    if promo.ctaType == DeepLinks.ctaSubscription || promo.ctaType == DeepLinks.ctaURL {
                        Button(promo.ctaLabel.isEmpty ? T("news_cta_default") : promo.ctaLabel, action: onTap)
                            .font(.caption.bold())
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Radar.accent, in: Capsule())
                            .foregroundStyle(Radar.onAccent)
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.caption.bold()).foregroundStyle(Radar.textSec)
                        .frame(width: 28, height: 28)
                        .background(Radar.surface2, in: Circle())
                }
                .accessibilityLabel(T("promo_close"))
            }
            .padding(12)
            GeometryReader { g in
                Radar.accent.opacity(0.7)
                    .frame(width: g.size.width * max(0, remaining / Self.autoHide), height: 3)
            }
            .frame(height: 3)
        }
        .background(Radar.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Radar.accent.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
        .accessibilityElement(children: .contain)
        .task {
            // Auto-hide (counts as dismiss, same as Android).
            while remaining > 0 && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                withAnimation(.linear(duration: 0.1)) { remaining -= 0.1 }
            }
            if !Task.isCancelled { onClose() }
        }
    }
}
