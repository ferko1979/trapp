import SwiftUI

/// PT6 decoy (2026-12-22, port of Android Decoys.kt): an empty trap that looks like a real one of the player's
/// choice. The server sends it only while it is switched on (game_settings/global.decoy.enabled) and only next to
/// the bag's items, so otherwise nothing is visible. Somebody else's decoy is never marked: the server tells it
/// only in the answer that finishes the disarm.
struct DecoyBag: Equatable {
    struct Disguise: Equatable, Identifiable {
        let trapTypeId: String
        let placementSeconds: Int
        var id: String { trapTypeId }
    }

    var item: TrapInventoryItem
    let disguises: [Disguise]

    /// `decoy` of getMyTrapInventory (asked for with decoy: true).
    init?(_ m: [String: Any]?) {
        guard let m else { return nil }
        item = TrapInventoryItem(m)
        disguises = m.list("disguises").compactMap { d in
            guard let id = d.str("trapTypeId") else { return nil }
            return Disguise(trapTypeId: id, placementSeconds: d.int("placementHoldSeconds") ?? 0)
        }
    }
}

/// What the finished disarm of a decoy says (last tapTrapDisarm answer); nil = it was a real trap.
struct DecoyFound: Equatable {
    let points: Int
    let own: Bool

    init?(_ answer: [String: Any]) {
        guard let d = answer.map("decoy") else { return nil }
        points = d.int("points") ?? 0
        own = d.bool("own")
    }
}

enum Decoys {
    /// Key of the decoy's own pictures in TrapAssetStore; never a trap type on the map.
    static let type = "decoy"
    static let emoji = "🎭"
}

/// The decoy's own section in the bag; tapping it asks what it should look like.
struct DecoySection: View {
    let decoy: DecoyBag
    let traps: [TrapInventoryItem]
    /// 12-23: stopped after a capture.
    let blocked: Bool
    let onPlace: (TrapInventoryItem) -> Void

    private var item: TrapInventoryItem { decoy.item }

    var body: some View {
        Section {
            NavigationLink {
                DecoyPicker(decoy: decoy, traps: traps, onPlace: onPlace)
            } label: {
                HStack(spacing: 12) {
                    TrapIconView(iconUrl: item.iconUrl, emoji: Decoys.emoji, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(T("decoy_name")).font(.headline).foregroundStyle(Radar.gold)
                        Text(T("decoy_desc")).font(.caption).foregroundStyle(Radar.textSec)
                        if item.bagCount < item.maxBagSlots {
                            if item.refillPaused {
                                Text("⏸ " + T("ios_bag_refill_paused")).font(.caption2).foregroundStyle(Radar.gold)
                            } else if let s = item.secondsUntilNextRefill, s > 0 {
                                Text(T("bag_refill_in", BagRow.format(s))).font(.caption2).foregroundStyle(Radar.gold)
                            }
                        }
                    }
                    Spacer()
                    Text("\(item.bagCount)/\(item.maxBagSlots)").font(.subheadline.monospacedDigit()).foregroundStyle(Radar.gold)
                }
                .opacity(item.bagCount > 0 ? 1 : 0.5)
            }
            .disabled(blocked || item.bagCount <= 0 || decoy.disguises.isEmpty)
        }
        .listRowBackground(Radar.gold.opacity(0.1))
    }
}

private struct DecoyPicker: View {
    let decoy: DecoyBag
    let traps: [TrapInventoryItem]
    let onPlace: (TrapInventoryItem) -> Void

    var body: some View {
        List {
            Section {
                ForEach(decoy.disguises) { d in
                    if let trap = traps.first(where: { $0.trapTypeId == d.trapTypeId }) {
                        Button { onPlace(trap.asDecoy()) } label: {
                            HStack(spacing: 12) {
                                TrapIconView(iconUrl: trap.iconUrl, emoji: trap.displayEmoji, size: 32)
                                Text(trap.name).font(.headline).foregroundStyle(Radar.text)
                                Spacer()
                                Text("⏱ " + clockText(d.placementSeconds)).font(.caption.monospacedDigit()).foregroundStyle(Radar.textMuted)
                            }
                        }
                    }
                }
            } header: {
                Text(T("decoy_pick_info")).textCase(nil)
            }
        }
        .navigationTitle(T("decoy_pick"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
