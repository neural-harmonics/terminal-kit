import TerminalCore
import TerminalRuntime
import Foundation
import notify
import SwiftTerm

/// Capture completed commands and rendered output independently of editor state.
final class ShellIntegration {
    private(set) var readiness:TerminalReadiness = .starting
    private var zle = false
    private var awaitingPrompt = false
    private var pendingCommand:UUID?
    private var precedingLine:(BufferLine,UInt64)?
    func didType(command:UUID?) {
        pendingCommand = command
        if readiness == .ready { readiness = command == nil ? .editing : .running }
    }
    func initializationExpired() {
        if readiness == .starting { readiness = .unavailable }
    }
    private var start: Position?
    private var output: Position?
    private(set) var activity = ShellActivity()
    private(set) var recent = [ShellActivity]()

    func launch(_ shell: String) -> [String] {
        let root = Bundle.main.executableURL!.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources").appendingPathComponent("Remote/integration/v1")
        let basic = [shell,"-i"]
        guard session.shellIntegration == true else { return basic }
        let name = URL(fileURLWithPath:shell).lastPathComponent
        func available(_ file:String) -> Bool {
            FileManager.default.isReadableFile(atPath:root.appendingPathComponent(file).path)
        }
        switch name {
        case "bash" where available("bash"):
            return [shell,"--rcfile",root.appendingPathComponent("bash").path,"-i"]
        case "zsh" where available(".zshenv") && available(".zshrc"):
            setenv("VIRGY_ZDOTDIR",ProcessInfo.processInfo.environment["ZDOTDIR"] ?? "",1)
            setenv("ZDOTDIR",root.path,1)
        case "fish" where available("fish"):
            setenv("VIRGY_FISH_HOOK",root.appendingPathComponent("fish").path,1)
            return basic + ["--init-command","source \"$VIRGY_FISH_HOOK\"; set -e VIRGY_FISH_HOOK"]
        default: break
        }
        return basic
    }

    func observe(_ screen: Terminal) {
        zle = (session.executable as NSString).lastPathComponent == "zsh"
        screen.registerOscHandler(code:7) { [weak self] bytes in
            let prefix = "file://localhost"
            guard let self, bytes.count <= 8192, let uri = String(bytes:bytes,encoding:.utf8),
                  uri.hasPrefix(prefix+"/"), let path = String(uri.dropFirst(prefix.count)).removingPercentEncoding,
                  path.rangeOfCharacter(from:.controlCharacters) == nil else { return }
            self.activity.directory = path
            self.publish()
        }
        screen.registerOscHandler(code:133) { [weak self,weak screen] bytes in
            guard let self, let screen, bytes.count <= 32772, !screen.isCurrentBufferAlternate else { return }
            let marker = String(decoding:bytes,as:UTF8.self)
            // The explicit handshake also identifies a default SSH shell
            // whose executable was selected on the remote host.
            if marker == "V;A" { self.zle = true }
            if self.zle {
                switch marker {
                case "V;ready" where self.activity.started == nil && self.pendingCommand == nil:
                    self.readiness = .ready
                case "V;editing" where self.activity.started == nil:
                    self.readiness = .editing
                case "V;finish" where self.activity.started == nil:
                    self.readiness = .starting
                case "V;A": self.mark("A",screen)
                default:
                    if marker.hasPrefix("V;C;") {
                        let entry = String(decoding:marker.utf8.dropFirst(4).prefix(8192),as:UTF8.self)
                        self.mark("C",screen,command:entry)
                    } else if marker.hasPrefix("V;D;") {
                        self.mark(String(marker.dropFirst(2)),screen)
                    }
                }
            } else if bytes.count < 64 {
                // Bash and Fish still delimit the command on the grid.
                self.mark(marker,screen)
            }
        }
    }

    private func mark(_ marker: String,_ screen: Terminal,command:String? = nil) {
        let cursor = screen.getCursorLocation()
        let end = Position(col:cursor.x,row:screen.getTopVisibleRow()+cursor.y)
        func text(_ begin: Position?) -> String {
            guard var begin, begin.row <= end.row, begin.col <= screen.cols else { return "" }
            if end.row-begin.row > 200 { begin = Position(col:0,row:end.row-200) }
            let value = screen.getText(start:begin,end:end).trimmingCharacters(in:.newlines)
            return String(decoding:value.utf8.suffix(8192),as:UTF8.self)
        }
        switch marker {
        case "A":
            guard activity.started == nil else { return }
            readiness = .starting
            pendingCommand = nil
            awaitingPrompt = !zle
        case "B":
            guard awaitingPrompt, activity.started == nil else { return }
            awaitingPrompt = false
            start = end
            readiness = .ready
        case "C":
            guard activity.started == nil else { return }
            readiness = .running
            awaitingPrompt = false
            activity = ShellActivity(id:pendingCommand,directory:activity.directory,started:Date(),command:command ?? text(start))
            pendingCommand = nil
            precedingLine = screen.bufferLine(atRow:end.row-1).map { ($0,$0.generation) }
            start = nil
            output = end
            publish()
        default:
            guard marker.hasPrefix("D;"), let code = Int(marker.dropFirst(2)), (0...255).contains(code),
                  let began = activity.started else { return }
            readiness = .starting
            activity.elapsed = max(0,Date().timeIntervalSince(began))
            if (activity.elapsed ?? 0) >= 10 {
                let name = "local.virgy.terminal."+session.id.uuidString
                // Pair the wake-up with the outcome, even when no terminal pane is attached.
                var token:Int32 = 0
                if notify_register_check(name,&token) == NOTIFY_STATUS_OK {
                    defer { notify_cancel(token) }
                    let seconds = UInt64(activity.elapsed ?? 0)
                    notify_set_state(token,(seconds << 8) | UInt64(code))
                    notify_post(name)
                } else { notify_post(name) }
            }
            activity.started = nil
            activity.code = code
            // A long listing may rotate the scrollback buffer. Never fall
            // back to unrelated rows if the start of the result was lost.
            if activity.id == nil {
                activity.output = text(output)
                activity.truncated = activity.output.utf8.count >= 8192 || end.row - (output?.row ?? 0) > 200
            } else if let begin = output, begin.col <= screen.cols,
                      let (line,generation) = precedingLine, line.generation == generation,
                      let row = stride(from:end.row-1,through:max(0,end.row-2049),by:-1).first(where:{ screen.bufferLine(atRow:$0) === line }) {
                let first = Position(col:begin.col,row:row+1)
                let value = screen.getText(start:first,end:end).trimmingCharacters(in:.newlines)
                activity.truncated = value.utf8.count > 65536
                activity.output = String(decoding:value.utf8.prefix(65536),as:UTF8.self)
            } else {
                activity.truncated = true
            }
            precedingLine = nil
            output = nil
            recent = Array((recent + [activity]).suffix(24))
            publish()
        }
    }
    private(set) var revision: UInt64 = 0
    private func publish() {
        revision &+= 1
        for peer in peers.values where !peer.preview && !peer.statusOnly {
            peer.send(Packet(kind:"activity",shellActivity:activity))
        }
    }
}
