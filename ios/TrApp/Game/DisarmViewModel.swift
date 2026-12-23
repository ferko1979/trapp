import Foundation
import FirebaseFunctions

/// Reveal → disarm → collect flow for a nearby trap (port of Android TrapDisarmViewModel).
@MainActor
final class DisarmViewModel: ObservableObject {
    enum State: Equatable {
        case idle
        case nearby(NearbyTrap)
        case revealing(NearbyTrap, progress: Double, required: Double, tooFar: Bool, countdown: Int?)
        case disarming(NearbyTrap, sessionId: String, progress: Double, required: Double, metersToClose: Int, countdown: Int?)
        case capturedWhileDisarming(NearbyTrap)
        /// `trapTypeId` selects the `disarmed_self` scene picture (12-21); may be empty.
        /// `decoy`: it was a decoy (PT6), nil = a real trap.
        case complete(trapName: String, iconKey: String, trapTypeId: String, decoy: DecoyFound?)
        case error(String)
    }

    @Published var state: State = .idle
    /// Traps in the 250 m alert radius (for the map danger rings).
    @Published private(set) var nearby: [NearbyTrap] = []

    private var alerted = Set<String>()
    private var loop: Task<Void, Never>?
    /// GameViewModel removes the collected trap from the map right away.
    var onCollected: ((String) -> Void)?
    private var liveDistance = -1
    private var outOfRange = 0
    /// Consecutive failed taps without a server answer (disarming takes minutes since 12-21, so one
    /// network hiccup must not end it).
    private var networkFailures = 0
    private static let maxNetworkFailures = 20

    private var activeTrapId: String? {
        switch state {
        case .nearby(let t), .revealing(let t, _, _, _, _), .disarming(let t, _, _, _, _, _): return t.trapId
        default: return nil
        }
    }

    func onLocationResponse(_ data: [String: Any]) {
        let traps = data.list("nearbyTraps").compactMap(NearbyTrap.fromServer)
        nearby = traps
        if let id = activeTrapId, let updated = traps.first(where: { $0.trapId == id }) {
            liveDistance = updated.distanceMeters
            if case .nearby = state { state = .nearby(updated) }
        }
        for trap in traps where !alerted.contains(trap.trapId) {
            alerted.insert(trap.trapId)
            if state == .idle { state = .nearby(trap) }
        }
        let ids = Set(traps.map(\.trapId))
        alerted = alerted.filter { ids.contains($0) || $0 == activeTrapId }
    }

    // STEP 1: reveal (1 s server taps)
    func startReveal(_ trap: NearbyTrap) {
        loop?.cancel(); outOfRange = 0
        state = .revealing(trap, progress: 0, required: 5, tooFar: false, countdown: nil)
        loop = Task {
            while !Task.isCancelled, case .revealing = state {
                do {
                    let r = try await Backend.call(.revealNearbyTrap, ["trapId": trap.trapId, "incrementSeconds": 1])
                    DailyQuestsModel.shared.onResponse(r)
                    outOfRange = 0
                    if r.bool("revealed") {
                        await startDisarm(trap, fallbackSeconds: r.double("disarmHoldSeconds") ?? 5)
                        return
                    }
                    state = .revealing(trap, progress: r.double("progressSeconds") ?? 0,
                                       required: r.double("requiredHoldSeconds") ?? 5, tooFar: false, countdown: nil)
                } catch {
                    if handleRangeError(error, trap: trap) { return }
                    if case .revealing(let t, let p, let req, _, _) = state, Self.isCloser(error) {
                        state = .revealing(t, progress: p, required: req, tooFar: true,
                                           countdown: max(0, trap.disarmLeaveSeconds - outOfRange))
                    } else if !Self.isCloser(error) {
                        state = .error(ServerErrorText.of(error, fallback: "disarm_reveal_failed")); return
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // STEP 2: start the disarm session
    private func startDisarm(_ trap: NearbyTrap, fallbackSeconds: Double) async {
        do {
            let r = try await Backend.call(.startTrapDisarm, ["trapId": trap.trapId])
            guard let sessionId = r.str("sessionId") else { return }
            let required = r.double("requiredHoldSeconds") ?? fallbackSeconds
            outOfRange = 0
            state = .disarming(trap, sessionId: sessionId, progress: 0, required: required, metersToClose: 0, countdown: nil)
            tapDisarm(trap, sessionId: sessionId)
        } catch {
            let msg = FunctionsFailure(error).message
            if msg.hasPrefix("inside-trap-zone") { state = .capturedWhileDisarming(trap); return }
            if msg.hasPrefix("closer") {
                let p = msg.split(separator: ":").map(String.init)
                let needed = p.count > 1 ? Int(p[1]) ?? 1 : 1
                let dist = p.count > 2 ? Int(p[2]) ?? currentDistance(trap) : currentDistance(trap)
                let range = p.count > 3 ? Int(p[3]) ?? trap.disarmRadiusMeters : trap.disarmRadiusMeters
                state = .error(T("disarm_move_closer_detail", needed, dist, range)); return
            }
            state = .error(ServerErrorText.of(error, fallback: "disarm_start_failed"))
        }
    }

    // STEP 3: disarm taps
    private func tapDisarm(_ trap: NearbyTrap, sessionId: String) {
        loop?.cancel(); networkFailures = 0
        loop = Task {
            while !Task.isCancelled, case .disarming = state {
                do {
                    let r = try await Backend.call(.tapTrapDisarm, ["sessionId": sessionId, "incrementSeconds": 1])
                    DailyQuestsModel.shared.onResponse(r)
                    outOfRange = 0; networkFailures = 0
                    if r.bool("disarmed") {
                        await collect(r.string("trapId", trap.trapId), trapTypeId: trap.trapTypeId, decoy: DecoyFound(r)); return
                    }
                    if case .disarming(let t, let s, let p, let req, _, _) = state {
                        state = .disarming(t, sessionId: s, progress: p + 1, required: req, metersToClose: 0, countdown: nil)
                    }
                } catch {
                    if handleRangeError(error, trap: trap) { return }
                    if Self.isCloser(error), case .disarming(let t, let s, let p, let req, _, _) = state {
                        let parts = FunctionsFailure(error).message.split(separator: ":")
                        let needed = parts.count > 1 ? Int(parts[1]) ?? 1 : max(1, currentDistance(trap) - trap.disarmRadiusMeters)
                        state = .disarming(t, sessionId: s, progress: p, required: req, metersToClose: needed,
                                           countdown: max(0, trap.disarmLeaveSeconds - outOfRange))
                    } else if !Self.isCloser(error) {
                        networkFailures += 1
                        if !FunctionsFailure(error).isTransient || networkFailures >= Self.maxNetworkFailures {
                            state = .error(ServerErrorText.of(error, fallback: "disarm_failed")); return
                        }
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // STEP 4: collect into the bag
    private func collect(_ trapId: String, trapTypeId: String, decoy: DecoyFound?) async {
        let r = try? await Backend.call(.disarmAndCollectTrap, ["trapId": trapId])
        let serverTypeId = r?.string("trapTypeId") ?? ""
        let typeId = serverTypeId.isEmpty ? trapTypeId : serverTypeId
        state = .complete(trapName: r?.string("trapName", "Trap") ?? "Trap", iconKey: r?.string("iconKey") ?? "",
                          trapTypeId: typeId, decoy: decoy)
        OnboardingModel.shared.practiceDisarmDone()
        Task { await TrapAssetStore.shared.ensureCatalog(for: typeId) }   // disarmed_self scene (12-21)
        // Promo triggers after_disarm / disarms_total; shown after the success card is closed.
        if r != nil {
            PromoManager.shared.onDisarmSuccess()
            RatingPrompt.shared.recordWin()
            onCollected?(trapId)
        }
    }

    /// true = the loop must stop (captured, or left the range for too long).
    private func handleRangeError(_ error: Error, trap: NearbyTrap) -> Bool {
        let f = FunctionsFailure(error)
        guard f.isFailedPrecondition else { return false }
        if f.message.hasPrefix("inside-trap-zone") { state = .capturedWhileDisarming(trap); return true }
        if f.message.hasPrefix("closer") {
            outOfRange += 1
            if outOfRange >= trap.disarmLeaveSeconds { cancel(); return true }
        }
        return false
    }

    private static func isCloser(_ error: Error) -> Bool {
        let f = FunctionsFailure(error); return f.isFailedPrecondition && f.message.hasPrefix("closer")
    }

    private func currentDistance(_ trap: NearbyTrap) -> Int { liveDistance > 0 ? liveDistance : trap.distanceMeters }

    func cancel() {
        loop?.cancel(); loop = nil; outOfRange = 0
        // Same as Android cancelActiveDisassembly: tell the server the session is over.
        if case .disarming(_, let sessionId, _, _, _, _) = state {
            Backend.fire(.cancelTrapDisarm, ["sessionId": sessionId])
        }
        state = .idle
    }

    func dismiss() {
        let wasComplete: Bool
        if case .complete = state { wasComplete = true } else { wasComplete = false }
        loop?.cancel(); state = .idle
        // Store rating prompt only after the reward card is closed, never over it.
        if wasComplete { RatingPrompt.shared.maybeAsk() }
    }
}
