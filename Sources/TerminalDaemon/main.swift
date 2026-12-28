import Foundation
import OSLog
import TerminalCore
import TerminalRuntime

typealias Packet = TerminalPacket
typealias Wire = TerminalWire

let startupLog = Logger(subsystem: "org.neuralharmonics.TerminalKit", category: "session-startup")
func startup<T>(_ stage: String, _ operation: () throws -> T) -> T {
  do { return try operation() } catch {
    let cause = error as NSError
    let detail = "\(stage): \(cause.localizedDescription) (\(cause.domain) \(cause.code))"
    startupLog.error("\(detail, privacy:.public)")
    FileHandle.standardError.write(Data((detail + "\n").utf8))
    exit(EXIT_FAILURE)
  }
}

// A versioned host may retire old helper directories while a PTY is
// detached. Hold the shared directory lease for the life of this process.
if let executable = Bundle.main.executableURL {
  let version = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  if version.deletingLastPathComponent().lastPathComponent == "versions" {
    let fd = open(version.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0, flock(fd, LOCK_SH | LOCK_NB) == 0 else { exit(EXIT_FAILURE) }
  }
}
signal(SIGPIPE, SIG_IGN)
umask(0o077)
var session = startup("Read session configuration") {
  try JSONDecoder().decode(
    TerminalRecord.self, from: FileHandle.standardInput.readDataToEndOfFile())
}

#if CARONTE_DIRECT_SSH_ONLY
guard session.remote == nil else { exit(EXIT_FAILURE) }
#endif
if let ssh = session.directSSH {
  guard session.remote == nil, session.executable == "/usr/bin/ssh", session.folderBookmark == nil,
        session.shellIntegration != true, (try? ssh.arguments(command: session.startupCommand)) != nil
  else { exit(EXIT_FAILURE) }
}
guard session.standaloneShell, session.terminalMode, !session.secret.isEmpty,
  session.folder.hasPrefix("/"), !session.folder.utf8.contains(0),
  session.executable.hasPrefix("/")
    || (session.remote?.valid == true && session.executable.isEmpty),
  !session.executable.utf8.contains(0)
else { exit(EXIT_FAILURE) }
let directory =
  ProcessInfo.processInfo.environment["TERMINAL_KIT_RECORDS"].map { URL(fileURLWithPath: $0) }
  ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
  .appendingPathComponent("TerminalKit/Sessions")
let record = directory.appendingPathComponent(session.id.uuidString)
unsetenv("TERMINAL_KIT_RECORDS")
let fm = FileManager.default
var scopedFolder: URL?
if let bookmark = session.folderBookmark {
  startup("Resolve working folder") {
    var stale = false
    var url: URL
    do {
      url = try URL(
        resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
        bookmarkDataIsStale: &stale)
    } catch {
      // Older builds passed an app-scoped bookmark to a separate executable.
      url = URL(fileURLWithPath: session.folder, isDirectory: true)
    }
    if url.startAccessingSecurityScopedResource() { scopedFolder = url }
    guard fm.isReadableFile(atPath: url.path) else { throw POSIXError(.EACCES) }
    session.folder = url.path
    if stale {
      session.folderBookmark = try url.bookmarkData(
        options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }
  }
}
let runtime = URL(fileURLWithPath: session.socket).deletingLastPathComponent()
startup("Prepare session socket") {
  try fm.createDirectory(
    at: runtime, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  var info = stat()
  guard lstat(runtime.path, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR,
    info.st_mode & 0o077 == 0
  else { throw POSIXError(.EACCES) }
  let ownership = open(session.socket + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
  guard ownership >= 0, flock(ownership, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EBUSY) }
  // A build predating the lock file may still own this socket.
  if let existing = try? Wire.endpoint(session.socket, listen: false) {
    close(existing)
    throw POSIXError(.EADDRINUSE)
  }
  unlink(session.socket)
}
let listener = startup("Listen on session socket") {
  try Wire.endpoint(session.socket, listen: true)
}
startup("Write session record") {
  try fm.createDirectory(
    at: record.deletingLastPathComponent(), withIntermediateDirectories: true,
    attributes: [.posixPermissions: 0o700])
  try JSONEncoder().encode(session).write(to: record, options: .atomic)
}

let state = DispatchQueue(label: "session")
final class Peer {
  let fd: Int32
  let writer = DispatchQueue(label: "attachment.output")
  var preview = false
  var statusOnly = false
  var queued = 0
  init(_ fd: Int32) { self.fd = fd }
  deinit { close(fd) }
  func send(_ packet: Packet) {
    if statusOnly && !["snapshot", "state", "exit"].contains(packet.kind) { return }
    let size = packet.value.utf8.count + 128 + (packet.delta?.cost ?? 0)
    queued += size
    guard queued <= 16 * 1024 * 1024 else {
      shutdown(fd, SHUT_RDWR)
      return
    }
    writer.async {
      do { try Wire.send(packet, to: self.fd) } catch { shutdown(self.fd, SHUT_RDWR) }
      state.async { self.queued -= size }
    }
  }
}
var peers: [Int32: Peer] = [:]
var control = TerminalControl(sessionID: session.id)
var sequence = 0
var history = ""
let terminal = TerminalSession()

@Sendable func currentStatus() -> String {
  terminal.remote?.status ?? (terminal.pid > 0 ? "Running" : "Finished")
}

@Sendable func currentSSHConnection() -> SSHConnectionState? {
  guard session.remote != nil else { return nil }
  return terminal.remote?.connectionState ?? .connecting
}

func broadcastStatus() {
  terminal.publishReadiness()
  for peer in peers.values {
    peer.send(
      Packet(
        kind: "state", requestID: control.epoch, status: currentStatus(),
        sshConnection: currentSSHConnection()))
  }
}

startup("Start terminal") {
  do { try state.sync { try terminal.start() } } catch {
    unlink(session.socket)
    try? fm.removeItem(at: record)
    throw error
  }
}

while true {
  let fd = accept(listener, nil, nil)
  guard fd >= 0 else { continue }
  _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
  DispatchQueue.global().async {
    let peer = Peer(fd)
    defer {
      state.sync {
        peers.removeValue(forKey: fd)
        control.detach(fd)
      }
    }
    var uid: uid_t = 0
    var gid: gid_t = 0
    guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
      let hello = try? Wire.readPacket(fd)
    else { return }
    guard ["hello/1", "preview/1", "status/1"].contains(hello.kind),
      hello.value == session.id.uuidString + session.secret
    else { return }
    state.sync {
      peer.preview = hello.kind == "preview/1"
      peer.statusOnly = hello.kind == "status/1"
      if !peer.preview && !peer.statusOnly {
        terminal.attach(peer)
        return
      }
      peers[fd] = peer
      if peer.preview {
        terminal.schedulePublish()
      } else {
        peer.send(
          Packet(kind: "snapshot", status: currentStatus(), sshConnection: currentSSHConnection()))
      }
    }
    while let packet = try? Wire.readPacket(fd) {
      if peer.preview || peer.statusOnly { return }
      state.sync {
        if packet.kind == "claim" {
          if let previous = control.owner, previous != fd {
            peers[previous]?.send(Packet(kind: "controlRevoked"))
          }
          peer.send(Packet(kind: "control", generation: control.claim(fd)))
          terminal.didClaim()
          return
        }
        guard control.owns(fd, generation: packet.generation) else { return }
        switch packet.kind {
        case "input":
          if let bytes = Data(base64Encoded: packet.value) { terminal.input(bytes) }
        case "scrollback": terminal.setHistoryLimit(packet.value)
        case "agentInput", "inspectInput":
          let sent = terminal.acceptAgentInput(packet) == true
          peer.send(
            Packet(
              kind: "agentReceipt", value: sent ? "sent" : "stale",
              agentRequestID: packet.agentRequestID, requestID: packet.requestID))
        case "resize": terminal.resize(packet.value)
        case "end": terminal.stopShell()
        default: break
        }
      }
    }
  }
}
