import Foundation

/// Metadata only. Never send command lines, screen contents, prompt text or keystrokes here.
public struct SessionActivity: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case idle, running, jobs, ssh, connected, disconnected, input, possibleSignIn, interactive, unknown,
            stopped
        public var label: String {
            switch self {
            case .idle: return "Idle"
            case .running: return "Running"
            case .jobs: return "Background jobs"
            case .ssh: return "SSH process"
            case .connected: return "SSH connected"
            case .disconnected: return "Disconnected"
            case .input: return "Needs input"
            case .possibleSignIn: return "Possible sign-in"
            case .interactive: return "Interactive"
            case .unknown: return "Unknown"
            case .stopped: return "Stopped"
            }
        }
    }
    public var kind: Kind
    public var process: String?
    public var directory: String?
    public var started: Date?
    public var elapsed: TimeInterval?
    public var exitCode: Int?
    public var live: Bool
    public var failed: Bool { exitCode.map { $0 != 0 } ?? false }
    public var sensitive: Bool { kind == .possibleSignIn }
    public var attention: Bool { sensitive || kind == .input || failed || kind == .disconnected }
    public var working: Bool { kind == .running || kind == .jobs }
    public var label: String {
        if let exitCode, kind == .idle || kind == .stopped {
            return exitCode == 0 ? "Completed" : "Failed · exit \(exitCode)"
        }
        return kind.label
    }
    public init(_ kind: Kind, live: Bool = true) {
        self.kind = kind
        self.live = live
    }

    /// Only known tool names are safe to expose. A first token can itself be a credential.
    public static func tool(_ command: String) -> String? {
        let allowed: Set<String> = [
            "swift", "swiftc", "swift-build", "swift-test", "xcodebuild", "git", "cargo", "make", "cmake", "ninja",
            "go", "npm", "node", "pnpm", "yarn", "python", "python3", "ruby", "java", "gradle", "docker",
            "kubectl", "terraform", "rsync", "scp", "ssh", "tail", "less", "vim", "nvim", "nano", "sleep", "curl",
            "zsh", "bash", "fish", "sh", "pytest", "brew", "clang", "gcc", "top", "htop",
        ]
        guard let word = command.prefix(256).split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).first else {
            return nil
        }
        let name = (String(word) as NSString).lastPathComponent
        return allowed.contains(name) ? name : nil
    }

    public static func classify(
        readiness: TerminalReadiness, activity: ShellActivity,
        directSSH: Bool, ssh: SSHConnectionState?, children: Bool = false
    ) -> Self {
        if ssh == .lost || ssh == .unavailable { return Self(.disconnected, live: false) }
        if readiness == .disconnected || ssh == .stopped { return Self(.stopped, live: false) }
        if readiness == .authentication { return Self(.possibleSignIn) }
        if directSSH { return Self(.ssh) }
        var result = Self(.unknown)
        if readiness == .interactive {
            result.kind = .interactive
        } else if activity.started != nil || readiness == .running {
            result.kind = .running
            result.started = activity.started
        } else if readiness == .ready {
            result.kind = children ? .jobs : .idle
            if !children {
                result.exitCode = activity.code
                result.elapsed = activity.elapsed
            }
        } else if ssh == .connected {
            result.kind = .connected
        }
        if result.kind == .running || result.exitCode != nil { result.process = tool(activity.command) }
        if let path = activity.directory, path.hasPrefix("/"), path.utf8.count <= 1024,
            path.rangeOfCharacter(from: .controlCharacters) == nil
        {
            result.directory = path
        }
        return result
    }
}

public struct SessionPane: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let context: String
    public var activity: SessionActivity
    public init(id: UUID, name: String?, context: String, activity: SessionActivity) {
        self.id = id
        self.context = activity.sensitive ? "" : activity.process ?? activity.directory ?? context
        let folder = ((activity.directory ?? context) as NSString).lastPathComponent
        self.name = name?.nonempty ?? folder.nonempty ?? activity.process ?? "Shell"
        self.activity = activity
    }
}
extension String { fileprivate var nonempty: String? { isEmpty ? nil : self } }

public enum SessionFilter: String, CaseIterable {
    case all = "All terminals"
    case background = "In Background"
    case attention = "Needs Attention"
    case running = "Running Commands"
    public func includes(_ panes: [SessionPane], background: Bool) -> Bool {
        switch self {
        case .all: return true
        case .background: return background && panes.contains { $0.activity.live }
        case .attention: return panes.contains { $0.activity.attention }
        case .running: return panes.contains { $0.activity.working }
        }
    }
}

public enum SessionCloseChoice: String, CaseIterable {
    case ask = "Ask every time"
    case keep = "Keep running"
    case stop = "Review before stopping"
    public static let key = "terminalSessionCloseChoice"
    public static let showMenu = "terminalSessionMenu"
    public static let count = "terminalSessionCount"
    public static let badge = "terminalAttentionBadge"
    public static let notify = "terminalSessionAttention"
    public static let minutes = "terminalPromptReminder"
    public static func preferred(_ defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.string(forKey: key) ?? "") ?? .ask
    }
}

extension Array where Element == SessionPane {
    public var priorityPane: SessionPane? {
        first { $0.activity.sensitive } ?? first { $0.activity.attention } ?? first { $0.activity.working }
            ?? first
    }
    public var activitySummary: String {
        guard count != 1 else { return self[0].activity.label }
        var counts = [String: Int]()
        var order = [String]()
        for pane in self {
            let value = pane.activity
            let key = value.failed ? "failed" : value.exitCode == 0 ? "completed" : value.kind.label.lowercased()
            if counts[key] == nil { order.append(key) }
            counts[key, default: 0] += 1
        }
        let priority = ["possible sign-in", "needs input", "failed", "disconnected", "running", "background jobs"]
        order.sort {
            (priority.firstIndex(of: $0) ?? priority.count) < (priority.firstIndex(of: $1) ?? priority.count)
        }
        return order.map { "\(counts[$0]!) \($0)" }.joined(separator: " · ")
    }
}
