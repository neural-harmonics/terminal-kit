import Darwin
import Foundation
import SwiftTerm
import TerminalCore
import TerminalPTY
import TerminalRuntime

final class TerminalSession: TerminalDelegate {
  lazy var screen = Terminal(delegate: self)
  var fd: Int32 = -1
  var pid: pid_t = -1
  var rows = 24
  var lastFrame: TerminalFrame?
  private var cursorVisible = true
  private var scheduled = false
  private let hooks = ShellIntegration()
  private var stream = TerminalStream()
  // A transport may reconnect to the same worker with the same session ID.
  // Invalidate pending automation separately from manual keyboard control.
  var inputEpoch: String { control.epoch }
  private var lastReadiness: TerminalReadiness?
  private var initialization = UUID()
  private var readiness: TerminalReadiness {
    guard !stopping, remote?.connectionState != .stopping else { return .disconnected }
    if remote?.status == "Connecting" { return .starting }
    guard currentStatus() == "Running" else { return .disconnected }
    let row = screen.getCursorLocation().y
    if let line = screen.getLine(row: row)?.translateToString(trimRight: true),
      TerminalReadiness.privatePrompt(line)
    {
      return .authentication
    }
    if screen.isCurrentBufferAlternate || session.startupCommand != nil { return .interactive }
    guard session.shellIntegration == true else { return .unavailable }
    return hooks.readiness
  }

  private var lastActivity: SessionActivity?
  private var activityRevision: UInt64?
  private var children = [DispatchSourceProcess]()

  // Check at a prompt boundary, then follow child exit events instead of polling.
  private func backgroundJobs(_ next: TerminalReadiness) -> Bool {
    children.forEach { $0.cancel() }
    children.removeAll()
    guard next == .ready, pid > 0, session.directSSH == nil else { return false }
    var ids = [pid_t](repeating: 0, count: 64)
    let count = ids.withUnsafeMutableBytes {
      terminal_child_pids(pid, $0.baseAddress!.assumingMemoryBound(to: pid_t.self), Int32($0.count))
    }
    guard count > 0 else { return false }
    for child in ids where child > 0 {
      let source = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: state)
      source.setEventHandler { [weak self] in guard let self else { return }; self.publishActivity(self.readiness, force: true) }
      children.append(source)
      source.resume()
    }
    return !children.isEmpty
  }

  func activityPacket(kind: String) -> Packet {
    var packet = Packet(kind: kind, status: currentStatus(), sshConnection: currentSSHConnection())
    packet.sessionActivity = lastActivity
    return packet
  }

  private func publishActivity(_ next: TerminalReadiness, force: Bool = false) {
    guard force || next != lastReadiness || activityRevision != hooks.revision else { return }
    activityRevision = hooks.revision
    let value = SessionActivity.classify(readiness: next, activity: hooks.activity,
      directSSH: session.directSSH != nil, ssh: currentSSHConnection(), children: backgroundJobs(next))
    guard value != lastActivity else { return }
    lastActivity = value
    for peer in peers.values where peer.statusOnly {
      peer.send(activityPacket(kind: "state"))
    }
  }

  // Publish transitions after the corresponding grid delta on the session
  // queue. A late editor hook can recover even after the startup timeout.
  func publishReadiness() {

    let next = readiness
    publishActivity(next)
    guard next != lastReadiness else { return }
    control.update(next)
    lastReadiness = next
    if next == .starting {
      let attempt = UUID()
      initialization = attempt
      state.asyncAfter(deadline: .now() + 5) { [weak self] in
        guard let self, self.initialization == attempt, self.lastReadiness == .starting else {
          return
        }
        self.hooks.initializationExpired()
        self.publishReadiness()
      }
    }
    for peer in peers.values where !peer.preview && !peer.statusOnly {
      peer.send(Packet(kind: "readiness", terminalReadiness: next))
    }
  }

  func acceptAgentInput(_ packet: Packet) -> Bool {
    guard packet.requestID == inputEpoch, packet.terminalCursor == stream.cursor,
      let id = packet.agentRequestID, !hooks.recent.contains(where: { $0.id == id }),
      hooks.activity.id != id, let bytes = Data(base64Encoded: packet.value),
      !bytes.isEmpty, bytes.count <= 8193, let value = String(data: bytes, encoding: .utf8)
    else { return false }
    if packet.kind == "inspectInput" {
      guard readiness == .ready, hooks.activity.started == nil, value.last == "\r",
        TerminalOperation(action: .execute, value: String(value.dropLast())).input == bytes
      else { return false }
      input(bytes, command: id)
    } else {
      let current = readiness
      guard current == .interactive || (current == .running && hooks.activity.started != nil),
        TerminalOperation.keys.values.contains(value)
          || TerminalOperation(action: .text, value: value).input == bytes
      else { return false }
      input(bytes)
    }
    return true
  }
  private var stopping = false
  private var resizeCount = 0
  private(set) var remote: RemoteTerminal?

  func remoteOutput(_ data: Data) {
    screen.feed(byteArray: Array(data))
    emit(.output(data))
  }

  // A short command can finish before the launching pane claims control.
  // Retain its exit through the launch handshake, even if a preview connects first.
  private var claimed = false
  private var pendingExit: Int32?

  func didClaim() {
    claimed = true
    deliverPendingExit()
  }

  private func deliverPendingExit() {
    guard let code = pendingExit else { return }
    pendingExit = nil
    publishExit(code)
  }

  func finish(_ code: Int32) {
    if !claimed, session.startupCommand != nil {
      pendingExit = code
      state.asyncAfter(deadline: .now() + 5) { self.deliverPendingExit() }
      return
    }
    publishExit(code)
  }

  private func publishExit(_ code: Int32) {
    unlink(session.socket)
    unlink(session.socket + ".lock")
    try? fm.removeItem(at: record)
    for peer in peers.values {
      peer.send(
        Packet(
          kind: "exit", value: String(code), sshConnection: session.remote == nil ? nil : .stopped))
    }
    state.asyncAfter(deadline: .now() + 0.2) { exit(0) }
  }

  func attach(_ peer: Peer) {
    remote?.connect()
    // Connecting can broadcast a state change to existing peers. Register
    // this peer afterwards so its first packet is always the snapshot.
    peers[peer.fd] = peer
    peer.send(
      Packet(
        kind: "snapshot", requestID: inputEpoch, status: currentStatus(),
        sshConnection: currentSSHConnection()))
    if resizeCount < 16 || screen.isCurrentBufferAlternate,
      let events = stream.replay(after: stream.initialCursor)
    {
      for event in events { peer.send(Packet(kind: "delta", delta: event)) }
    } else {
      checkpoint(peer)
    }
    for item in hooks.recent { peer.send(Packet(kind: "past", shellActivity: item)) }
    peer.send(Packet(kind: "current", shellActivity: hooks.activity, terminalReadiness: readiness))
  }

  // Run on the same serial queue as PTY reads. A checkpoint and its next
  // delta therefore cannot overlap, even while a background command prints.
  private func checkpoint(_ peer: Peer) {
    let cursor = stream.cursor
    let size = TerminalFrame(columns: screen.cols, rows: screen.rows, drawing: "")
    peer.send(Packet(kind: "checkpoint", terminalCursor: cursor, terminalFrame: size))
    var bytes = Data()
    func flush() {
      guard !bytes.isEmpty else { return }
      peer.send(Packet(kind: "grid", value: bytes.base64EncodedString()))
      bytes.removeAll(keepingCapacity: true)
    }
    let top = screen.getTopVisibleRow()
    if !screen.isCurrentBufferAlternate {
      for row in 0..<top {
        guard let line = screen.bufferLine(atRow: row) else { continue }
        var text = ""
        var col = 0
        var previous: Attribute?
        while col < min(line.count, screen.cols) {
          let cell = line[col]
          let glyph = cell.getCharacter()
          if cell.attribute != previous {
            text += sgr(cell.attribute)
            previous = cell.attribute
          }
          text.append(glyph == "\0" ? " " : glyph)
          col += max(1, Int(cell.width))
        }
        bytes.append(contentsOf: (text + "\u{1b}[0m\r\n").utf8)
        if bytes.count >= 32768 { flush() }
      }
    } else {
      bytes.append(contentsOf: "\u{1b}[?1049h".utf8)
    }
    let frame = drawing()
    bytes.append(contentsOf: frame.drawing.utf8)
    bytes.append(contentsOf: sgr(screen.currentAttribute).utf8)
    switch screen.mouseMode {
    case .off: break
    case .x10: bytes.append(contentsOf: "\u{1b}[?9h".utf8)
    case .vt200: bytes.append(contentsOf: "\u{1b}[?1000h".utf8)
    case .buttonEventTracking: bytes.append(contentsOf: "\u{1b}[?1002h".utf8)
    case .anyEvent: bytes.append(contentsOf: "\u{1b}[?1003h".utf8)
    @unknown default: break
    }
    flush()
  }

  private func emit(_ payload: TerminalDelta.Payload) {
    if case .resize = payload { resizeCount += 1 }
    let packet = Packet(kind: "delta", delta: stream.append(payload))
    for peer in peers.values {
      if peer.preview { schedulePublish() } else if !peer.statusOnly { peer.send(packet) }
    }
    publishReadiness()
  }

  func stopShell() {
    if let remote {
      remote.stop()
      return
    }
    guard pid > 0, !stopping else { return }
    stopping = true
    let group = tcgetpgrp(fd)
    if group > 0 { kill(-group, SIGHUP) }
    kill(-pid, SIGHUP)
    state.asyncAfter(deadline: .now() + 1) {
      if self.pid > 0 { kill(-self.pid, SIGKILL) }
    }
  }

  func start() throws {
    screen.resize(cols: 80, rows: rows)
    unsetenv("NO_COLOR")
    setenv("TERM", "xterm-256color", 1)
    setenv("COLORTERM", "truecolor", 1)
    setenv("SHELL", session.executable, 1)
    if session.shellIntegration == true { hooks.observe(screen) }
    screen.changeScrollback(10_000)
    emit(.resize(columns: 80, rows: rows))
    if let host = session.remote {
      remote = RemoteTerminal(host: host)
      remote?.connect()
      return
    }
    let args: [String]
    if let ssh = session.directSSH {
      args = try ssh.arguments(command: session.startupCommand)
    } else {
      var launch = hooks.launch(session.executable)
      if let command = session.startupCommand { launch += ["-c", command] }
      args = launch
    }
    let pointers = args.map { strdup($0) }
    defer { pointers.forEach { free($0) } }
    guard pointers.allSatisfy({ $0 != nil }) else { throw POSIXError(.ENOMEM) }
    pid = assistant_spawn_pty(&fd, session.executable, session.folder, pointers + [nil])
    guard pid > 0 else { throw POSIXError(.EIO) }
    publishReadiness()
    let endpoint = fd
    let childPID = pid
    DispatchQueue.global().async {
      var bytes = [UInt8](repeating: 0, count: 8192)
      while true {
        let n = read(endpoint, &bytes, bytes.count)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { break }
        let chunk = Array(bytes.prefix(n))
        state.sync {
          self.screen.feed(byteArray: chunk)
          self.emit(.output(Data(chunk)))
        }
      }
      var status: Int32 = 0
      while waitpid(childPID, &status, 0) < 0 && errno == EINTR {}
      state.sync {
        close(endpoint)
        self.fd = -1
        self.pid = -1
        broadcastStatus()
        self.finish(status & 127 == 0 ? status >> 8 : 128 + (status & 127))
      }
    }
  }
  func schedulePublish() {
    guard !scheduled else { return }
    scheduled = true
    state.asyncAfter(deadline: .now() + .milliseconds(200)) {
      self.scheduled = false
      if peers.values.contains(where: { $0.preview }) { self.publish() }
    }
  }

  func showCursor(source: Terminal) { cursorVisible = true }
  func hideCursor(source: Terminal) { cursorVisible = false }

  private func sgr(_ attr: Attribute) -> String {
    var codes = ["0"]
    for (flag, code): (CharacterStyle, String) in [
      (.bold, "1"), (.dim, "2"), (.italic, "3"), (.underline, "4"), (.inverse, "7"),
      (.invisible, "8"), (.crossedOut, "9"),
    ] where attr.style.contains(flag) { codes.append(code) }
    for (color, prefix) in [(attr.fg, "38"), (attr.bg, "48")] {
      switch color {
      case .ansi256(let c): codes.append("\(prefix);5;\(c)")
      case .trueColor(let r, let g, let b): codes.append("\(prefix);2;\(r);\(g);\(b)")
      default: break
      }
    }
    return "\u{1b}[" + codes.joined(separator: ";") + "m"
  }

  private func drawing() -> TerminalFrame {
    let esc = "\u{1b}["
    var drawing = esc + "0m" + esc + "2J"
    var lines = [String]()
    var previous: Attribute?
    for row in 0..<screen.rows {
      guard let line = screen.getLine(row: row) else {
        lines.append("")
        continue
      }
      drawing += esc + "\(row+1);1H"
      var text = ""
      var column = 0
      while column < screen.cols {
        let cell = line[column]
        let char = cell.getCharacter()
        if cell.attribute != previous {
          drawing += sgr(cell.attribute)
          previous = cell.attribute
        }
        let glyph: Character = char == "\0" ? " " : char
        drawing.append(glyph)
        text.append(glyph)
        column += max(1, Int(cell.width))
      }
      while text.last == " " { text.removeLast() }
      lines.append(text)
    }
    history = lines.joined(separator: "\n")
    let cursor = screen.getCursorLocation()
    let position = esc + "\(cursor.y+1);\(cursor.x+1)H"
    let modes =
      esc + (cursorVisible ? "?25h" : "?25l") + esc + (screen.applicationCursor ? "?1h" : "?1l")
      + esc + (screen.bracketedPasteMode ? "?2004h" : "?2004l")
    // Very large alternating-color grids must still fit in a wire packet.
    if drawing.utf8.count > 150_000 {
      drawing = esc + "0m" + esc + "2J" + esc + "H" + lines.joined(separator: "\r\n")
    }
    return TerminalFrame(
      columns: screen.cols, rows: screen.rows, drawing: drawing + esc + "0m" + position + modes)
  }
  func publish() {
    // A preview has no reason to receive a sign-in screen or its replay history.
    let masked = readiness == .authentication
    lastFrame = masked ? TerminalFrame(columns: screen.cols, rows: screen.rows, drawing: "") : drawing()
    sequence += 1
    for peer in peers.values where peer.preview {
      peer.send(
        Packet(
          kind: "snapshot", value: masked ? "" : history, sequence: sequence, terminalFrame: lastFrame,
          status: peer.preview ? currentStatus() : nil, sshConnection: currentSSHConnection()))
    }
  }
  // Terminal replies (e.g. a cursor position report) are not user edits.
  func send(source: Terminal, data: ArraySlice<UInt8>) { write(Data(data)) }
  func isProcessTrusted(source: Terminal) -> Bool { false }
  func input(_ data: Data, command: UUID? = nil) {
    hooks.didType(command: command)
    publishReadiness()
    write(data)
  }
  private func write(_ data: Data) {
    remote?.input(data)
    if fd >= 0 {
      try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
    }
  }
  func setHistoryLimit(_ value: String) {
    guard let count = Int(value), (100...100_000).contains(count) else { return }
    screen.changeScrollback(count)
  }
  func resize(_ dimensions: String) {
    let parts = dimensions.split(separator: "x").compactMap { Int($0) }
    guard fd >= 0 || remote != nil, parts.count == 2, (2...400).contains(parts[0]),
      (2...160).contains(parts[1])
    else { return }
    if screen.cols == parts[0] && rows == parts[1] { return }
    rows = parts[1]
    screen.resize(cols: parts[0], rows: rows)
    if let remote {
      remote.resize(parts[0], rows)
    } else {
      _ = assistant_resize_pty(fd, Int32(parts[0]), Int32(rows))
    }
    emit(.resize(columns: parts[0], rows: rows))
  }
}
