import Foundation

/// The terminal-only subset of the original session wire format. The host
/// selects the storage directory separately, never from an untrusted record.
public struct TerminalRecord: Codable, Equatable, Identifiable {
    public var id: UUID
    public var directSSH: DirectSSH?
    public var remote: RemoteHost?
    public var title: String
    public var folder: String
    public var provider = "Shell"
    public var shellIntegration: Bool?
    public var shellIntegrationRestart: Bool?
    public var startupCommand: String?
    public var standaloneShell = true
    public var terminalMode = true
    public var folderBookmark: Data?
    public var executable: String
    public var secret = UUID().uuidString + UUID().uuidString

    public init(id: UUID, remote: RemoteHost? = nil, title: String, folder: String,
                shellIntegration: Bool = true, shellIntegrationRestart: Bool? = nil,
                startupCommand: String? = nil, folderBookmark: Data? = nil, executable: String, directSSH: DirectSSH? = nil) {
        self.id = id
        self.directSSH = directSSH
        self.remote = remote
        self.title = title
        self.folder = folder
        self.shellIntegration = shellIntegration
        self.shellIntegrationRestart = shellIntegrationRestart
        self.startupCommand = startupCommand
        self.folderBookmark = folderBookmark
        self.executable = executable
    }

    public var socket: String { "/tmp/osa-\(getuid())/\(id.uuidString)" }

    public static func read(id: UUID, directory: URL) -> Self? {
        let url = directory.appendingPathComponent(id.uuidString)
        guard let bytes = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode(Self.self, from: bytes),
              value.id == id, value.standaloneShell, value.terminalMode else { return nil }
        return value
    }
}

extension TerminalClient {
    public static func reuse(_ saved: TerminalRecord?) throws -> TerminalClient? {
        guard let saved else { return nil }
        do { return try TerminalClient(saved) }
        catch let error as POSIXError where [.ENOENT, .ECONNREFUSED].contains(error.code) { return nil }
    }

    public static func launch(_ value: TerminalRecord, daemonURL: URL, directory: URL) async throws -> TerminalClient {
        let child = Process(), pipe = Pipe()
        child.executableURL = daemonURL
        var environment = ProcessInfo.processInfo.environment
        environment["TERMINAL_KIT_RECORDS"] = directory.path
        child.environment = environment
        child.standardInput = pipe
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        try pipe.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(value))
        try pipe.fileHandleForWriting.close()
        for _ in 0..<100 {
            if TerminalRecord.read(id: value.id, directory: directory)?.secret == value.secret,
               let ready = try? TerminalClient(value) { return ready }
            if !child.isRunning { throw RemoteFailure("Shell launch failed. Check the starting directory.") }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw POSIXError(.ETIMEDOUT)
    }
}
