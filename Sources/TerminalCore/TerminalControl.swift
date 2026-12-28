import Foundation

/// Mutate on the same serial queue as PTY reads and attachment changes.
/// Descriptors may be reused, so ownership also requires the current generation.
public struct TerminalControl {
    public let sessionID: UUID
    public private(set) var owner: Int32?
    public private(set) var generation = 0
    public private(set) var epoch = UUID().uuidString
    public private(set) var state: TerminalReadiness = .starting

    public init(sessionID: UUID) { self.sessionID = sessionID }

    @discardableResult
    public mutating func claim(_ peer: Int32) -> Int {
        generation += 1
        owner = peer
        return generation
    }

    public mutating func detach(_ peer: Int32) {
        if owner == peer { owner = nil }
    }

    public mutating func update(_ readiness: TerminalReadiness) {
        if readiness == .disconnected && state != .disconnected { epoch = UUID().uuidString }
        state = readiness
    }

    public func owns(_ peer: Int32, generation: Int) -> Bool {
        owner == peer && self.generation == generation
    }
}
