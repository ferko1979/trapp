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
    /// `assets.icon` of the definition (https), shown instead of the emoji when present.
    let iconUrl: URL?
    /// The refill waits because today is not an active day yet (< 5 minutes of play) — 12-21.
    let refillPaused: Bool
    /// PT6: chosen for placement as a decoy that looks like this trap.
    private(set) var decoy = false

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
        iconUrl = TrapAssets(m.map("assets"))?.icon
        refillPaused = m.bool("refillPaused")
    }

    var displayEmoji: String { emoji.isEmpty ? "🪤" : emoji }

    func asDecoy() -> TrapInventoryItem { var copy = self; copy.decoy = true; return copy }
}

/// "Active day" of getMyTrapInventory (12-21): the bag refills only on days with at least
/// `minutesNeeded` minutes of play (counted from location reports). Every field may be missing.
struct TrapActivity: Equatable {
    let day: String
    let todayActive: Bool
    let minutesToday: Int
    let minutesNeeded: Int

    init?(_ m: [String: Any]?) {
        guard let m else { return nil }
        day = m.string("day")
        todayActive = m.bool("todayActive")
        minutesToday = max(0, m.int("minutesToday") ?? 0)
        minutesNeeded = max(1, m.int("minutesNeeded") ?? 5)
    }

    /// Minutes still needed today (at least 1 while the day is not active).
    var minutesLeft: Int { max(1, minutesNeeded - minutesToday) }
}

struct BagState: Equatable {
    var items: [TrapInventoryItem] = []
    var currentWeight: Double = 0
    var maxWeight: Double = 100
    var mapMinZoom: Double = 10
    /// Safe-place circle radius in metres (level-dependent: 500 / 1000 / 1500) and the number of
    /// active safe places (1–4) — getMyTrapInventory `safePlaceRadiusMeters` / `safePlaceCount`.
    var safeRadius: Double = 500
    var safeCount: Int = 1
    var loading = true
    var error: String?
    var lastSync: Date?
    var activity: TrapActivity? = nil
    /// PT6: nil while the server has decoys switched off.
    var decoy: DecoyBag? = nil
    /// 12-23: no new trap until then; nil = no running stop, or the server does not enforce it.
    var placementBlockedUntil: Date? = nil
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
    /// For reportUser.context (J3); empty when the server / push did not send them.
    let trapId: String
    let captureId: String
    /// PT5: until when the player may strike back (nil = no revenge).
    let revengeExpiresAt: Date?
    let revengeGentle: Bool
    /// 12-23: end of the running stop, the revenge time is counted from there (nil = no stop).
    let revengeStartsAt: Date?
    /// 12-23: no new trap until then; nil = the server does not enforce the stop.
    let placementBlockedUntil: Date?

    init(_ m: [String: Any]) {
        trapTypeId = m.string("trapTypeId"); iconKey = m.string("iconKey"); emoji = m.string("emoji")
        soundKey = m.string("soundKey")
        imageUrl = m.str("imageUrl").flatMap { $0.isEmpty ? nil : $0 }
        effectKind = m.string("effectKind", "warning"); effectValue = m.double("effectValue") ?? 0
        ownerUid = m.string("ownerUid"); ownerUsername = m.string("ownerUsername")
        trapId = m.string("trapId"); captureId = m.string("captureId")
        // Answer of updatePlayerLocation; PushService queues the push in the same shape.
        let revenge = m.map("revenge")
        revengeExpiresAt = revenge?.date("expiresAtMs"); revengeGentle = revenge?.bool("gentle") ?? false
        revengeStartsAt = revenge?.date("startsAtMs")
        placementBlockedUntil = m.date("placementBlockedUntilEpochMs")
    }
}

/// Someone walked into the player's trap ("trap_captured" push).
struct CaptureVictoryEvent: Identifiable, Equatable {
    let id = UUID()
    let emoji: String
    let capturedUsername: String
    let trapTypeId: String
    /// PT5: this capture was a revenge (points × this); 0 = no.
    let revengeMultiplier: Int
    let revengeGentle: Bool
    init(_ m: [String: Any]) {
        emoji = m.string("emoji"); capturedUsername = m.string("capturedUsername"); trapTypeId = m.string("trapTypeId")
        revengeMultiplier = m.int("revengeMultiplier") ?? 0; revengeGentle = m.bool("revengeGentle")
    }
}

/// A trap document on the map (traps collection).
struct MapTrap: Identifiable, Equatable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let ownerUid: String?
    let trapTypeId: String
    let status: String
    let isMine: Bool
    /// PT6: the server says it only about my own decoys.
    var decoy = false

    static func == (a: MapTrap, b: MapTrap) -> Bool {
        a.id == b.id && a.status == b.status && a.isMine == b.isMine && a.decoy == b.decoy
    }
}

/// One safe place (home base) from `users/{uid}.homeBases` (12-07). The first
/// `BagState.safeCount` places are active, the rest are paused (kept, but they do not protect).
/// The circle radius is level-dependent and comes from getMyTrapInventory (`BagState.safeRadius`).
struct HomeBase: Identifiable, Equatable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    static func == (a: HomeBase, b: HomeBase) -> Bool {
        a.id == b.id && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
    }

    /// `users.homeBases` (12-07), or the legacy single `homeBase` as one place with id "home"
    /// (same rule as backend safePlaceLogic.ts `safePlacesOf` and the webapp `homeBasesOf`).
    static func list(from d: [String: Any]) -> [HomeBase] {
        var out: [HomeBase] = []
        for p in d.list("homeBases") {
            guard let lat = p.double("lat"), let lng = p.double("lng") else { continue }
            let id = p.string("id")
            out.append(HomeBase(id: id.isEmpty ? "p\(out.count + 1)" : id, coordinate: .init(latitude: lat, longitude: lng)))
        }
        if !out.isEmpty { return out }
        if let hb = d.map("homeBase"), let lat = hb.double("lat"), let lng = hb.double("lng") {
            return [HomeBase(id: "home", coordinate: .init(latitude: lat, longitude: lng))]
        }
        return []
    }
}

/// A safe place with its position in the list and whether the player's plan covers it (map + sheet).
struct HomeBaseZone: Identifiable, Equatable {
    let base: HomeBase
    let index: Int
    let active: Bool
    var id: String { base.id }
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
