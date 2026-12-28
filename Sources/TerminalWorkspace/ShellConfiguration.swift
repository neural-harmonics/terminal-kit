import AppKit
import TerminalCore
import TerminalRuntime

/// Host-owned persistence, bookmarks, SSH preparation and lifecycle hooks.
@MainActor public protocol ShellConfiguration {
    var id: UUID { get }
    var recordDirectory: URL { get }
    var directSSH: DirectSSH? { get }
    var remoteHost: RemoteHost? { get }
    var title: String { get }
    var executable: String { get }
    var integration: Bool? { get }
    var startupCommand: String? { get }
    var bookmark: Data? { get }
    func validateDirectory() async throws -> String
    func shellWillStop(_ id: UUID)
    func shellDidStop(_ id: UUID)
    func didObserve(_ id: UUID, _ activity: ShellActivity)
}

public extension ShellConfiguration {
    var directSSH: DirectSSH? { nil }
    var terminalRecord: TerminalRecord? { TerminalRecord.read(id: id, directory: recordDirectory) }
    func shellWillStop(_ id: UUID) {}
    func shellDidStop(_ id: UUID) {}
    func didObserve(_ id: UUID, _ activity: ShellActivity) {}
}

public enum ShellShortcut: String {
    case splitRight, splitDown, closeSplit, closePane, newTerminal, saveLayout, terminalSettings
    case focusLeft, focusRight, focusUp, focusDown, terminalAgent
    case zoomIn, zoomOut, zoomReset, find, findNext, findPrevious, selectAll, copy, paste, clear, scrollTop, scrollBottom

    public static func standard(_ event: NSEvent) -> Self? {
        let flags = event.modifierFlags.intersection([.command,.option,.shift,.control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == [.command, .option] {
            return [123: .focusLeft, 124: .focusRight, 125: .focusDown, 126: .focusUp][event.keyCode]
        }
        if flags == [.command, .shift] {
            return ["g": .findPrevious, "d": .splitDown, "+": .zoomIn][key]
        }
        guard flags == .command else { return nil }
        return ["d": .splitRight, "i": .terminalAgent, "f": .find, "g": .findNext,
                "a": .selectAll, "c": .copy, "v": .paste, "k": .clear,
                "=": .zoomIn, "-": .zoomOut, "0": .zoomReset][key]
    }
}
