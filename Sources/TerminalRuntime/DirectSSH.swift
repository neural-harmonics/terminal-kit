import Foundation

/// A normal interactive OpenSSH login. The local PTY owns ssh for its lifetime.
/// No credentials, remote worker identifiers or initialization scripts are stored.
public struct DirectSSH: Codable, Equatable {
    public let destination: String
    public let directory: String
    public let shell: String

    public init(destination: String, directory: String = "~", shell: String = "") {
        self.destination = destination
        self.directory = directory
        self.shell = shell
    }

    public var validDestination: Bool {
        let parts = destination.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count <= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.first != "-" && part.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    || "._:-".utf8.contains($0)
            }
        }
    }

    public func arguments(command: String?) throws -> [String] {
        guard validDestination else { throw RemoteFailure("Enter an SSH alias or user@hostname.") }
        guard (directory == "~" || directory.hasPrefix("/")), shell.isEmpty || shell.hasPrefix("/"),
              [directory, shell, command ?? ""].allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil })
        else { throw RemoteFailure("Use ~ or an absolute remote directory and a valid shell path.") }
        var argv = ["/usr/bin/ssh", "-tt", "--", destination]
        // Leave the default login completely to OpenSSH, including config and authentication.
        if directory == "~", shell.isEmpty, command == nil { return argv }
        func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let prefix = directory == "~" ? "" : "cd " + quote(directory) + " && "
        let executable = shell.isEmpty ? "\"$SHELL\"" : quote(shell)
        argv.append(prefix + "exec " + executable + (command.map { " -c " + quote($0) } ?? " -l"))
        return argv
    }
}
