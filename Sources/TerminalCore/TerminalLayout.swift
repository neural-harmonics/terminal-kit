import Foundation

public indirect enum TerminalTree: Codable, Equatable {
    case pane(UUID)
    case split(UUID, Bool, Double, TerminalTree, TerminalTree)

    public var terminals: [UUID] {
        switch self {
        case .pane(let id): return [id]
        case .split(_,_,_,let a,let b): return a.terminals + b.terminals
        }
    }
    public func replacing(_ id: UUID, with replacement: TerminalTree?) -> TerminalTree? {
        switch self {
        case .pane(let leaf): return leaf == id ? replacement : self
        case .split(let key,let vertical,let fraction,let a,let b):
            guard let first = a.replacing(id,with:replacement) else { return b }
            guard let second = b.replacing(id,with:replacement) else { return a }
            return .split(key,vertical,fraction,first,second)
        }
    }
    // The closest leaf on the other side of the deepest shared divider.
    public func sibling(of id: UUID) -> UUID? {
        guard case .split(_,_,_,let a,let b) = self else { return nil }
        if a.terminals.contains(id) { return a.sibling(of:id) ?? b.terminals.first }
        if b.terminals.contains(id) { return b.sibling(of:id) ?? a.terminals.last }
        return nil
    }

    public mutating func divide(_ id: UUID, fraction: Double) {
        guard case .split(let key,let vertical,let old,var a,var b) = self else { return }
        if key != id { a.divide(id,fraction:fraction); b.divide(id,fraction:fraction) }
        self = .split(key,vertical,key == id ? min(0.95,max(0.05,fraction)) : old,a,b)
    }
}

public enum TerminalAgentPlacement: String, Codable, CaseIterable {
    case left, right, bottom
}

/// Preferences only. Effective sizes and input ownership belong to the live pane.
public struct TerminalAgentLayout: Codable, Equatable {
    public var placement: TerminalAgentPlacement
    public var width: CGFloat
    public var height: CGFloat

    public init(placement: TerminalAgentPlacement = .bottom, width: CGFloat = 360, height: CGFloat = 300) {
        self.placement = placement
        self.width = width
        self.height = height
    }
}

// Legacy leaves use the terminal UUID as both configuration and session ID.
// Additional leaves reference that configuration and have their own daemon ID.
public struct TerminalPaneState: Codable, Equatable {
    public init(terminal: UUID, directory: String? = nil, profile: UUID? = nil, zoom: Int = 0) {
        self.terminal = terminal
        self.directory = directory
        self.profile = profile
        self.zoom = zoom
    }

    public let terminal: UUID
    public var directory: String?
    public var profile: UUID?
    public var zoom = 0
    public var agentLayout: TerminalAgentLayout?
    public var displayName: String?
}

public struct TerminalLayout: Codable, Identifiable, Equatable {
    public init(id: UUID = UUID(), name: String = "New layout", color: String = "blue", customColor: String? = nil, tree: TerminalTree, focus: UUID, panes: [UUID:TerminalPaneState]? = nil) {
        self.id = id
        self.name = name
        self.color = color
        self.customColor = customColor
        self.tree = tree
        self.focus = focus
        self.panes = panes
    }

    public var id = UUID()
    public var name = "New layout"
    public var color = "blue"
    public var customColor: String?
    public var tree: TerminalTree
    public var focus: UUID
    public var panes: [UUID:TerminalPaneState]?

    public func state(_ id:UUID) -> TerminalPaneState { panes?[id] ?? TerminalPaneState(terminal:id) }

    public mutating func set(_ state:TerminalPaneState, for id:UUID) {
        if panes == nil { panes = [:] }
        panes?[id] = state
    }

    public mutating func remove(_ id:UUID) -> Bool {
        guard let remaining = tree.replacing(id,with:nil) else { return false }
        if focus == id { focus = tree.sibling(of:id) ?? remaining.terminals[0] }
        tree = remaining
        panes?[id] = nil
        return true
    }

    public mutating func insert(_ new: UUID, beside id: UUID, vertical: Bool) {
        guard tree.terminals.contains(id), !tree.terminals.contains(new) else { return }
        tree = tree.replacing(id,with:.split(UUID(),vertical,0.5,.pane(id),.pane(new))) ?? tree
        focus = new
    }
}
