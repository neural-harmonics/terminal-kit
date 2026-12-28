import TerminalCore
import TerminalRuntime
import Foundation
import CryptoKit

/// All mutable state lives on the daemon's session queue. Each transport is
/// disposable. The worker token and consumed byte offset survive SSH failures.
final class RemoteTerminal {
    private struct Event: Decodable {
        let Kind: String
        let Offset: Int64
        let Data: Foundation.Data?
        let Code: Int32
    }
    private let host: RemoteHost
    private let writer = DispatchQueue(label:"terminal.ssh.writer")
    private var process: Process?
    private var pipe: FileHandle?
    private var offset: Int64 = 0
    private var create = true
    private var stopping = false
    private var delay = 1
    private(set) var status = "Connecting"
    var connectionState: SSHConnectionState {
        if status == "Finished" { return .stopped }
        if stopping { return .stopping }
        if status == "Running" || status.hasPrefix("Replay expired") { return .connected }
        if !create { return .lost }
        return status == "Connecting" ? .connecting : .unavailable
    }

    init(host: RemoteHost) { self.host = host }

    func connect() {
        guard process == nil, status != "Finished" else { return }
        status = "Connecting"
        broadcastStatus()
        do {
            let ssh = try host.command("terminal " + host.id)
            #if DEBUG
            // The fixture exercises the real helper through disposable pipes.
            if host.destination == "virgy-mock.invalid",
               let home = ProcessInfo.processInfo.environment["VIRGY_MOCK_SSH_HOME"] {
                ssh.executableURL = URL(fileURLWithPath:home+"/.osx-assistant/assistant-helper")
                ssh.arguments = ["terminal",host.id]
                ssh.environment = ["HOME":home,"SHELL":"/bin/bash","PATH":"/usr/bin:/bin"]
            }
            #endif
            let input = Pipe(), output = Pipe()
            ssh.standardInput = input
            ssh.standardOutput = output
            ssh.standardError = FileHandle.nullDevice
            try ssh.run()
            process = ssh
            pipe = input.fileHandleForWriting
            let token = Data(SHA256.hash(data:Data(("worker-"+session.secret).utf8))).base64EncodedString()
            write(["Token":token,"Create":create,"Offset":offset,
                   "StartupCommand":session.startupCommand ?? "",
                   "Integration":session.shellIntegration == true,"Folder":session.folder,"Shell":session.executable])
            DispatchQueue.global().async {
                let file = output.fileHandleForReading
                var pending = Data()
                while true {
                    let chunk = file.availableData
                    if chunk.isEmpty { break }
                    pending.append(chunk)
                    while let end = pending.firstIndex(of:10) {
                        let line = pending[..<end]
                        guard let event = try? JSONDecoder().decode(Event.self,from:line) else {
                            ssh.terminate()
                            break
                        }
                        pending.removeSubrange(...end)
                        state.sync { if self.process === ssh { self.receive(event) } }
                    }
                    if pending.count > 128*1024 { ssh.terminate(); break }
                }
                ssh.waitUntilExit()
                state.async {
                    guard self.process === ssh else { return }
                    self.process = nil
                    self.pipe = nil
                    if self.status != "Finished" { self.disconnected() }
                }
            }
        } catch { disconnected() }
    }

    private func disconnected() {
        control.update(.disconnected)
        status = "Disconnected"
        broadcastStatus()
        state.asyncAfter(deadline:.now() + .seconds(delay)) {
            if self.stopping || control.owner != nil { self.connect() }
        }
        delay = min(30,delay*2)
    }
    private func receive(_ event: Event) {
        switch event.Kind {
        case "ready":
            create = false
            delay = 1
            status = "Running"
            broadcastStatus()
            if stopping { stop() }
            else { resize(terminal.screen.cols,terminal.screen.rows) }
        case "output":
            guard let data = event.Data, event.Offset == offset else { process?.terminate(); return }
            offset += Int64(data.count)
            terminal.remoteOutput(data)
        case "overflow":
            status = "Replay expired. Stop or restart the existing shell."
            broadcastStatus()
        case "exit":
            status = "Finished"
            terminal.finish(event.Code)
        default: process?.terminate()
        }
    }
    private func write(_ message: [String:Any]) {
        guard let pipe, var line = try? JSONSerialization.data(withJSONObject:message) else { return }
        line.append(10)
        let bytes = line
        writer.async { try? pipe.write(contentsOf:bytes) }
    }
    func input(_ data: Data) {
        if status == "Running" { write(["Input":data.base64EncodedString()]) }
    }
    func resize(_ cols: Int,_ rows: Int) {
        if status == "Running" { write(["Cols":cols,"Rows":rows]) }
    }
    func stop() {
        stopping = true
        broadcastStatus()
        if process == nil { connect() } else { write(["Stop":true]) }
    }
}
