import Foundation
import Darwin

public final class TerminalClient: @unchecked Sendable {
    public let fd: Int32
    private let lock = NSLock()
    public init(_ session: TerminalRecord, preview: Bool = false, statusOnly: Bool = false) throws {
        fd = try TerminalWire.endpoint(session.socket, listen: false)
        let kind = statusOnly ? "status/1" : preview ? "preview/1" : "hello/1"
        do { try TerminalWire.send(TerminalPacket(kind:kind, value:session.id.uuidString + session.secret), to:fd) } catch { close(fd); throw error }
    }
    deinit { close(fd) }
    public func receive() throws -> TerminalPacket { try TerminalWire.readPacket(fd) }
    public func setReadTimeout(seconds: Int) throws {
        var timeout = timeval(tv_sec:seconds,tv_usec:0)
        guard setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout.size(ofValue:timeout))) == 0
        else { throw POSIXError(.EIO) }
    }
    public func cancel() { shutdown(fd, SHUT_RDWR) }
    public func command(_ packet: TerminalPacket) throws {
        lock.lock()
        defer { lock.unlock() }
        try TerminalWire.send(packet, to: fd)
    }
}
