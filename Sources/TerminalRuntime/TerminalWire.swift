import Foundation
import TerminalCore

public struct TerminalPacket: Codable, Sendable {
    public init(kind: String, value: String = "", generation: Int = 0, sequence: Int = 0, terminalCursor: TerminalCursor? = nil, agentRequestID: UUID? = nil, shellActivity: ShellActivity? = nil, shellPrompt: Bool? = nil, terminalReadiness: TerminalReadiness? = nil, delta: TerminalDelta? = nil, terminalFrame: TerminalFrame? = nil, requestID: String? = nil, status: String? = nil, sshConnection: SSHConnectionState? = nil) {
        self.kind = kind
        self.value = value
        self.generation = generation
        self.sequence = sequence
        self.terminalCursor = terminalCursor
        self.agentRequestID = agentRequestID
        self.shellActivity = shellActivity
        self.shellPrompt = shellPrompt
        self.terminalReadiness = terminalReadiness
        self.delta = delta
        self.terminalFrame = terminalFrame
        self.requestID = requestID
        self.status = status
        self.sshConnection = sshConnection
    }

    public var kind: String
    public var value = ""
    public var generation = 0
    public var sequence = 0
    public var terminalCursor: TerminalCursor?
    public var agentRequestID: UUID?
    public var shellActivity: ShellActivity?
    public var sessionActivity: SessionActivity?
    public var shellPrompt: Bool?
    public var terminalReadiness: TerminalReadiness?
    public var delta: TerminalDelta? = nil
    public var terminalFrame: TerminalFrame? = nil
    public var requestID: String? = nil
    public var status: String? = nil
    public var sshConnection: SSHConnectionState? = nil
}

public enum TerminalWire {
    public static func endpoint(_ path: String, listen server: Bool) throws -> Int32 {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                server ? bind(fd, $0, size) : connect(fd, $0, size)
            }
        }
        guard result == 0, !server || Darwin.listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        var uid: uid_t = 0, gid: gid_t = 0
        if !server && (getpeereid(fd, &uid, &gid) != 0 || uid != getuid()) {
            close(fd)
            throw POSIXError(.EACCES)
        }
        var enabled: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled)))
        return fd
    }

    public static func readPacket(_ fd: Int32) throws -> TerminalPacket {
        func exact(_ count: Int) throws -> Data {
            var bytes = Data(count: count)
            var offset = 0
            while offset < count {
                let n = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress! + offset, count - offset) }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(.ECONNRESET) }
                offset += n
            }
            return bytes
        }
        let size = try exact(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...1048576).contains(size) else { throw POSIXError(.EMSGSIZE) }
        return try JSONDecoder().decode(TerminalPacket.self, from: exact(size))
    }

    public static func send(_ packet: TerminalPacket, to fd: Int32) throws {
        let payload = try JSONEncoder().encode(packet)
        guard payload.count <= 1048576 else { throw POSIXError(.EMSGSIZE) }
        var size = UInt32(payload.count).bigEndian
        let frame = withUnsafeBytes(of: &size) { Data($0) } + payload
        try frame.withUnsafeBytes { buffer in
            var offset = 0
            while offset < frame.count {
                let n = write(fd, buffer.baseAddress! + offset, frame.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(.EPIPE) }
                offset += n
            }
        }
    }
}
