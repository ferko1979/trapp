import Foundation
import CoreLocation

/// A trap close to the player, from the `nearbyTraps` field of updatePlayerLocation (Android NearbyTrap).
struct NearbyTrap: Identifiable, Equatable {
    let trapId: String
    let trapTypeId: String
    let iconKey: String
    var distanceMeters: Int
    let radiusMeters: Int          // capture zone — step in = trapped
    let disarmRadiusMeters: Int    // max distance to reveal / disarm
    let disarmLeaveSeconds: Int
    let placementLeaveSeconds: Int
    let lat: Double
    let lng: Double
    var id: String { trapId }

    /** Danger alerts only for traps this close (matches the backend). */
    static let alertRadius = 250

    static func fromServer(_ m: [String: Any]) -> NearbyTrap? {
        let trapId = m.string("trapId")
        guard !trapId.isEmpty else { return nil }
        let radius = m.int("radiusMeters") ?? 25
        let distance = m.int("distanceMeters") ?? 999
        guard distance <= alertRadius else { return nil }
        let disarm = m.int("disarmRadiusMeters").flatMap { $0 > radius ? $0 : nil } ?? radius + 1
        return NearbyTrap(trapId: trapId, trapTypeId: m.string("trapTypeId"), iconKey: m.string("iconKey"),
                          distanceMeters: distance, radiusMeters: radius, disarmRadiusMeters: disarm,
                          disarmLeaveSeconds: max(1, m.int("disarmLeaveSeconds") ?? 15),
                          placementLeaveSeconds: max(1, m.int("placementLeaveSeconds") ?? 15),
                          lat: m.double("lat") ?? 0, lng: m.double("lng") ?? 0)
    }
}

/// One row of getMyTrapInventory (Android TrapInventoryItem + toTrapInventoryItem()).
struct TrapInventoryItem: Identifiable, Equatable {
    let id: String
    let trapTypeId: String
    let bagCount: Int
    let maxBagSlots: Int
    let weight: Double
    let effectiveRefillHours: Double
    var secondsUntilNextRefill: Int64?
    let canRefillNow: Bool
    let blockedBySlots: Bool
    let blockedByWeight: Bool
    let name: String
    let iconKey: String
    let effectKind: String
    let description: String
    let emoji: String
    let imageUrl: String?

    init(_ m: [String: Any]) {
        trapTypeId = m.string("trapTypeId")
        let fallbackName = trapTypeId.replacingOccurrences(of: "_", with: " ").capitalized
        name = m.str("localizedName") ?? m.str("name") ?? (fallbackName.isEmpty ? "Trap" : fallbackName)
        let kind = m.string("effectKind")
        effectKind = (kind.isEmpty || kind == "none") ? (trapTypeId.isEmpty ? "none" : "warning") : kind
        description = m.str("localizedDescription") ?? m.string("description")
        id = m.string("id", trapTypeId)
        bagCount = m.int("bagCount") ?? 0
        maxBagSlots = m.int("maxBagSlots") ?? 0
        weight = m.double("weight") ?? 0
        effectiveRefillHours = m.double("effectiveRefillHours") ?? 0
        secondsUntilNextRefill = m.int64("secondsUntilNextRefill")
        canRefillNow = m.bool("canRefillNow")
        blockedBySlots = m.bool("blockedBySlots")
        blockedByWeight = m.bool("blockedByWeight")
        iconKey = m.str("iconKey") ?? (trapTypeId.isEmpty ? "default" : trapTypeId)
        emoji = m.string("emoji")
        imageUrl = m.str("imageUrl")
    }

    var displayEmoji: String { emoji.isEmpty ? "🪤" : emoji }
}

struct BagState: Equatable {
    var items: [TrapInventoryItem] = []
    var currentWeight: Double = 0
    var maxWeight: Double = 100
    var mapMinZoom: Double = 10
    var loading = true
    var error: String?
    var lastSync: Date?
}

/// The player walked into a trap (updatePlayerLocation.captured or a "trap_captured_you" push).
struct TrappedEvent: Identifiable, Equatable {
    let id = UUID()
    let trapTypeId: String
    let iconKey: String
    let soundKey: String
    let emoji: String
    let imageUrl: String?
    let effectKind: String
    let effectValue: Double
    let ownerUid: String
    let ownerUsername: String

    init(_ m: [String: Any]) {
        trapTypeId = m.string("trapTypeId"); iconKey = m.string("iconKey"); emoji = m.string("emoji")
        soundKey = m.string("soundKey")
        imageUrl = m.str("imageUrl").flatMap { $0.isEmpty ? nil : $0 }
        effectKind = m.string("effectKind", "warning"); effectValue = m.double("effectValue") ?? 0
        ownerUid = m.string("ownerUid"); ownerUsername = m.string("ownerUsername")
    }
}

/// Someone walked into the player's trap ("trap_captured" push).
struct CaptureVictoryEvent: Identifiable, Equatable {
    let id = UUID()
    let emoji: String
    let capturedUsername: String
    init(_ m: [String: Any]) { emoji = m.string("emoji"); capturedUsername = m.string("capturedUsername") }
}

/// A trap document on the map (traps collection).
struct MapTrap: Identifiable, Equatable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let ownerUid: String?
    let trapTypeId: String
    let status: String
    let isMine: Bool

    static func == (a: MapTrap, b: MapTrap) -> Bool { a.id == b.id && a.status == b.status && a.isMine == b.isMine }
}

struct HomeBase: Equatable {
    let coordinate: CLLocationCoordinate2D
    let radiusMeters: Double
    static func == (a: HomeBase, b: HomeBase) -> Bool {
        a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
            && a.radiusMeters == b.radiusMeters
    }
}

/// Daily login / day-1 hourly rewards (claimLoginReward, claimHourlyDay1Reward).
struct RewardEvent: Identifiable {
    struct Award: Hashable { let iconEmoji: String; let label: String; let cards: Int; let xp: Int; let bagRefill: Int }
    let id = UUID()
    let streak: Int
    let isDay1: Bool
    var hourIndex: Int? = nil
    let awards: [Award]
}
