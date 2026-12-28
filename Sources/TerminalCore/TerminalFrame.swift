import Foundation

public struct TerminalFrame: Codable, Sendable, Hashable {
    public init(columns: Int, rows: Int, drawing: String) {
        self.columns = columns
        self.rows = rows
        self.drawing = drawing
    }

    public let columns: Int
    public let rows: Int
    public let drawing: String
}

public enum SSHConnectionState: String, Codable, Sendable {
    case connecting, connected, unavailable, lost, stopping, stopped

    public var afterTransportLoss: Self {
        switch self {
        case .connected, .lost: .lost
        case .stopping, .stopped: self
        case .connecting, .unavailable: .unavailable
        }
    }
}
