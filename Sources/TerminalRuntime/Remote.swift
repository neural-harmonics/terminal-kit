import Foundation

public struct RemoteHost: Codable, Identifiable, Equatable {
    public init(id: String, destination: String, account: String, platform: String, version: String, providers: [String], removing: Bool = false, providerPaths: [String:String]? = nil, providerCandidates: [String:[String]]? = nil) {
        self.id = id
        self.destination = destination
        self.account = account
        self.platform = platform
        self.version = version
        self.providers = providers
        self.removing = removing
        self.providerPaths = providerPaths
        self.providerCandidates = providerCandidates
    }

  public let id: String
  public let destination: String
  public let account: String
  public let platform: String
  public let version: String
  public let providers: [String]
  public var removing = false
  public var providerPaths: [String:String]? = nil
  public var providerCandidates: [String:[String]]? = nil

  public var valid: Bool {
    id.range(of: "^osa1-[0-9a-f]{32}$", options: .regularExpression) != nil && id.count == 37
  }
  public static let helper = #""$HOME/.osx-assistant/assistant-helper""#
  public func command(_ action: String) throws -> Process {
    guard valid else { throw RemoteFailure("Invalid installation ID") }
    return try Self.ssh(destination, Self.helper + " " + action)
  }
  public static func ssh(_ destination: String, _ command: String) throws -> Process {
    guard
      destination.range(of: "^[A-Za-z0-9_][A-Za-z0-9_.@:-]*$", options: .regularExpression) != nil,
      !destination.contains(where: { $0.isWhitespace })
    else { throw RemoteFailure("Enter an SSH alias or user@hostname.") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
    let target = destination
    let script = command
    p.arguments = [
      "-T", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes", "-oConnectTimeout=10",
      "-oServerAliveInterval=10", "-oServerAliveCountMax=2", "-oClearAllForwardings=yes",
      "-oForwardAgent=no", "--", target, script,
    ]
    return p
  }
}

public struct RemoteFailure: LocalizedError {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}
