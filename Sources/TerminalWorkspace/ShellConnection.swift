import SwiftUI
import Combine
import SwiftTerm
import MetalKit
import AgentProviders
import TerminalCore
import TerminalRuntime
import TerminalUI

@MainActor public final class ShellConnection: NSObject, ObservableObject, @preconcurrency TerminalViewDelegate {
    @Published public var status = "Starting" {
        didSet {
            if oldValue == "Running" && status != oldValue { invalidateControl() }
            if status == "Disconnected" || status == "Error" || status.hasPrefix("Finished") { finishReplay() }
        }
    }
    @Published public var alternate = false
    @Published public var showAgent = false
    @Published public var agentLayout = TerminalAgentLayout()
    public var agentHeight: CGFloat {
        get { agentLayout.height }
        set { agentLayout.height = newValue }
    }

    let blockedInput = PassthroughSubject<Void, Never>()

    func discardManualInput() {
        pendingInput.removeAll()
        guard let shell = view as? ShellView else { return }
        if shell.window?.firstResponder === shell { shell.inputContext?.discardMarkedText() }
        shell.unmarkText()
    }

    func blockManualInput() -> Bool {
        guard agent.running else { return false }
        blockedInput.send()
        return true
    }

    public func takeControl() {
        guard agent.running else { return }
        discardManualInput()
        agent.stop("Keyboard control returned to you.")
        if let shell = view as? ShellView {
            shell.focused()
            shell.window?.makeFirstResponder(shell)
        }
    }

    public func toggleAgent() {
        showAgent.toggle()
        if !showAgent, let view { view.window?.makeFirstResponder(view) }
    }
    public let finder = TerminalFind()
    let commandHistory = CommandTranscript()
    public var commandHistoryEnabled: Bool { commandHistory.enabled }
    /// The hooks available to the current shell are fixed at launch.
    public var shellIntegrationEnabled: Bool? { connectedSession?.shellIntegration }

    /// Configure this pane independently of whether its view is currently mounted.
    public func configureCommandHistory(enabled: Bool, scrollback: Int, cacheLargeResults: Bool = false) {
        let history = commandHistory
        history.lineLimit = max(1, scrollback)
        history.setCaching(enabled && cacheLargeResults)
        guard history.enabled != enabled else { return }
        history.enabled = enabled
        if enabled {
            for record in recent { history.append(record) }
        } else {
            history.clear(keepingPrompt: true)
        }
    }
    public let agent: TerminalAgent
    public override init() { agent = TerminalAgent(); super.init() }
    public init(registry: ProviderRegistry) { agent = TerminalAgent(registry: registry); super.init() }
    private var directory: URL?
    private var onActivity: ((UUID, ShellActivity) -> Void)?
    public private(set) var lease = UUID()
    @Published private var daemonReadiness:TerminalReadiness?
    @Published private var legacyPrompt = false
    public var readiness:TerminalReadiness {
        if status == "Starting" || status == "Connecting" { return .starting }
        guard hasControl, !expired else { return .disconnected }
        if let daemonReadiness { return daemonReadiness }
        // Surviving Bash and Fish daemons can still validate their prompt
        // marker. Old Zsh (including an unknown SSH login shell) cannot
        // distinguish a replaced prompt from unfinished input.
        if authenticationPrompt { return .authentication }
        if alternate || connectedSession?.startupCommand != nil { return .interactive }
        if activity.started != nil { return .running }
        guard supportsAgentInput, let session = connectedSession, session.shellIntegration == true,
              ["bash","fish"].contains((session.executable as NSString).lastPathComponent),
              tracksPrompt else { return .unavailable }
        return legacyPrompt ? .ready : .editing
    }
    public var promptReady:Bool { daemonReadiness.map { $0 == .ready } ?? legacyPrompt }
    public var canOfferRestart:Bool {
        guard !restarting, hasControl, let session = connectedSession, session.shellIntegration == true,
              session.shellIntegrationRestart != true else { return false }
        return !supportsAgentInput || readiness == .unavailable
    }
    private var epoch:String?
    public var supportsAgentInput:Bool { epoch != nil }
    private var restartDraft:AgentDraft?
    public private(set) var receipt = 0
    private var pendingAgentInput:(id:UUID,command:Bool)?
    public private(set) var agentReceipt:(id:UUID,sent:Bool)?
    private var legacyCommand:UUID?
    private var tracksPrompt = false
    public private(set) var lastResize:UInt64?
    public var cursor:TerminalCursor? { position }
    private var connectedSession:TerminalRecord?
    public var onInvalidated:(() -> Void)?
    public func invalidateControl() {
        lease = UUID()
        pendingAgentInput = nil
        agentReceipt = nil
        legacyCommand = nil
        tracksPrompt = false
        legacyPrompt = false
        agent.endSession()
        onInvalidated?()
    }
    public func observePrompt(_ marker:String) {
        // Track only prompt geometry while disabled so live activation
        // preserves every row of an already-displayed multiline prompt.
        if commandHistory.enabled || marker == "A" || marker == "V;A",
           let shell = view as? ShellView, !shell.getTerminal().isCurrentBufferAlternate {
            commandHistory.observe(marker, view: shell, replaying: replaying)
        }
        guard daemonReadiness == nil else { return }
        if marker == "B" { tracksPrompt = true; legacyCommand = nil }
        legacyPrompt = marker == "B"
    }
    public var canAutomate:Bool {
        guard hasControl, !expired, let session = connectedSession, let pulseID,
              session.id == pulseID, let directory,
              let current = TerminalRecord.read(id: pulseID, directory: directory) else { return false }
        return current.secret == session.secret
    }
    public func sendAgent(_ data:Data, id:UUID, lease:UUID, cursor:TerminalCursor?, command:Bool) throws {
        guard self.lease == lease, canAutomate, let client, position == cursor, let cursor, let epoch else {
            throw RemoteFailure("Terminal changed before dispatch. Nothing was sent.")
        }
        guard pendingAgentInput == nil else { throw RemoteFailure("Previous input unconfirmed. Check the pane before continuing.") }
        guard command ? readiness == .ready : readiness.acceptsInteractiveInput else {
            throw RemoteFailure("Terminal state changed. Nothing was sent.")
        }
        pendingAgentInput = (id,command)
        agentReceipt = nil
        let packet = TerminalPacket(kind:command ? "inspectInput" : "agentInput",value:data.base64EncodedString(),
                            generation:generation,terminalCursor:cursor,agentRequestID:id,requestID:epoch)
        writer.async { do { try client.command(packet) } catch { client.cancel() } }
    }
    @Published public var activity = ShellActivity()
    @Published public var recent = [ShellActivity]()
    @Published public var expandedBlocks = Set<UUID>()
    @Published public var renderer = ""
    @Published public var dimensions = ""
    // SwiftUI publication is deferred. A rapid A → B → A layout change must still
    // send the second A even when the published dimensions have not caught up.
    private var requestedDimensions = ""
    @Published public var issue = ""
    private var client: TerminalClient?
    private var generation = 0
    private var pendingInput = Data()
    public var pendingSession: String?
    private var position: TerminalCursor?
    private var feeding = false
    public var onExit: (() -> Void)?
    public var onBackgroundStart: ((String) -> Void)?
    public var onRestart: (() -> Void)?
    private var restarting = false
    private var expired = false
    private let writer = DispatchQueue(label:"terminal.input")
    public weak var view: TerminalView?

    public var daemonURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("TerminalDaemon")
    public var hasControl: Bool { client != nil && generation > 0 && status == "Running" }

    public func waitForControl() async throws {
        for _ in 0..<200 {
            if status.hasPrefix("Finished") || (generation > 0 && status == "Running") { return }
            if !issue.isEmpty || status == "Disconnected" { break }
            try await Task.sleep(for:.milliseconds(30))
        }
        throw RemoteFailure(issue.isEmpty ? "Shell unavailable (\(status))." : issue)
    }

    private var pulseID: UUID?
    public func connect(_ config: any ShellConfiguration, existingOnly:Bool = false, freshOnly:Bool = false) async {
        if connectedSession != nil { disconnect() }
        pulseID = config.id
        directory = config.recordDirectory
        onActivity = config.didObserve
        do {
            var session = config.terminalRecord
            let ssh = config.directSSH
            if config.remoteHost == nil, session?.remote != nil {
                // A legacy helper-backed record is never a direct login. Do not reconnect,
                // overwrite a live session, or launch a new helper with the old token.
                guard try TerminalClient.reuse(session) == nil else {
                    throw RemoteFailure("This legacy session is still running. Close it in the original app before connecting.")
                }
                guard ssh != nil else { throw RemoteFailure("Reconnect the saved SSH host before opening this pane.") }
            }
            var existing = try TerminalClient.reuse(session)
            if freshOnly && (existing != nil || session?.remote != nil) {
                throw RemoteFailure("Another session is already present.")
            }
            if existing == nil {
                guard !existingOnly else { throw RemoteFailure("Terminal session unavailable.") }
                let folder = try await config.validateDirectory()
                guard ssh != nil || config.remoteHost != nil || FileManager.default.isExecutableFile(atPath:config.executable) else {
                    throw RemoteFailure("Shell unavailable. Choose another shell.")
                }
                try Task.checkCancellation()
                guard config.terminalRecord == session else { throw RemoteFailure("Session changed during launch.") }
                // A lost local bridge can be rebuilt with the same worker token.
                // A fresh launch must never replace an unconfirmed remote session.
                let value = session.flatMap { $0.remote == nil || ssh != nil ? nil : $0 } ??
                    TerminalRecord(id:config.id,remote:config.remoteHost,title:config.title,folder:folder,
                                    shellIntegration:ssh == nil && config.integration != false,shellIntegrationRestart:restartDraft == nil ? nil : true,
                                    startupCommand:config.startupCommand,folderBookmark:ssh == nil ? config.bookmark : nil,
                                    executable:ssh == nil ? config.executable : "/usr/bin/ssh",directSSH:ssh)
                existing = try await TerminalClient.launch(value, daemonURL: daemonURL, directory: config.recordDirectory)
                session = config.terminalRecord
            }
            try Task.checkCancellation()
            guard let session else { throw RemoteFailure("Terminal did not start.") }
            if session.secret != pendingSession { pendingInput.removeAll() }
            pendingSession = nil
            guard let connection = existing else { throw RemoteFailure("Terminal did not start.") }
            connectedSession = session
            client = connection
            try connection.command(TerminalPacket(kind:"claim"))
            DispatchQueue.global().async { [weak self] in
                while let packet = try? connection.receive() {
                    DispatchQueue.main.sync { if self?.client === connection { self?.receive(packet) } }
                }
                DispatchQueue.main.async {
                    guard let self, self.client === connection else { return }
                    self.client = nil
                    self.epoch = nil
                    if !self.status.hasPrefix("Finished") { self.status = "Disconnected" }
                }
            }
        } catch is CancellationError {} catch { issue = error.localizedDescription; status = "Error" }
    }
    public private(set) var replaying = true
    private func finishReplay() {
        guard replaying else { return }
        replaying = false
        guard let view = view as? ShellView else { return }
        if view.canScroll { view.scroll(toPosition:1) }
        view.needsDisplay = true
        if view.isUsingMetalRenderer { view.drawMetalFrameNow() }
        else { view.displayIfNeeded() }
        (view.superview as? ShellSurface.Mount)?.reveal()
    }

    public func disconnect() {
        finishReplay()
        commandHistory.clear()
        invalidateControl()
        daemonReadiness = nil
        epoch = nil
        generation = 0
        connectedSession = nil
        pendingSession = nil
        pendingInput.removeAll()
        client?.cancel()
        client = nil
    }
    private func receive(_ packet: TerminalPacket) {
        guard client != nil else { return }
        defer {
            if packet.terminalReadiness != nil || packet.kind == "agentReceipt" || packet.kind == "activity" {
                agent.terminalChanged()
            }
        }
        if let next = packet.terminalReadiness {
            daemonReadiness = next
            if next == .authentication { agent.stop("Enter authentication directly in the terminal.") }
            if next != .unavailable, let offer = agent.restartOffer { agent.cancelRestart(offer.id) }
        }
        switch packet.kind {
        case "readiness": break
        case "controlRevoked":
            disconnect()
            status = "Disconnected"
            issue = "Control moved to another view."
        case "agentReceipt":
            // Older daemons echo only the epoch. Keep a single outstanding
            // write until its receipt arrives, including across cancellation.
            guard let pending = pendingAgentInput, packet.requestID == epoch,
                  packet.agentRequestID == nil || packet.agentRequestID == pending.id else { return }
            pendingAgentInput = nil
            agentReceipt = (pending.id,packet.value == "sent")
            if packet.value == "sent" {
                receipt += 1
                legacyPrompt = false
                if pending.command && packet.agentRequestID == nil { legacyCommand = pending.id }
            }
        case "activity","current","past":
            guard var value = packet.shellActivity else { return }
            if let ready = packet.shellPrompt { legacyPrompt = ready; tracksPrompt = tracksPrompt || ready }
            if packet.kind == "activity", value.id == nil {
                if value.started != nil {
                    value.id = legacyCommand ?? (activity.started == value.started ? activity.id : nil)
                    legacyCommand = nil
                } else if activity.started != nil { value.id = activity.id }
            }
            if packet.kind == "past" || (packet.kind == "activity" && activity.started != nil && value.code != nil) {
                var record = value
                record.id = record.id ?? UUID()
                commandHistory.receive(record, replay: packet.kind == "past")
                recent = Array((recent + [record]).suffix(24))
                expandedBlocks.formIntersection(recent.compactMap(\.id))
                if packet.kind == "activity", let id = record.id { expandedBlocks.insert(id) }
            }
            if packet.kind != "past" {
                activity = value
                if let pulseID { onActivity?(pulseID,value) }
            }
        case "control":
            if generation > 0 { invalidateControl() }
            generation = packet.generation
            requestedDimensions = ""
            finishAgentRestartIfReady()
            if let view, !expired {
                resize(view)
                if let style = (view as? ShellView)?.paneStyle { updateScrollback(style.profile.scrollback) }
                // The daemon queues control after all history, including any
                // checkpoint grid. Reveal only the final, correctly sized frame.
                finishReplay()
                if !pendingInput.isEmpty {
                    if !agent.running { command("input",pendingInput.base64EncodedString()) }
                    pendingInput.removeAll()
                }
            }
        case "checkpoint":
            guard let frame = packet.terminalFrame, let cursor = packet.terminalCursor else { return }
            position = cursor
            feeding = true
            view?.getTerminal().resize(cols:frame.columns,rows:frame.rows)
            feeding = false
        case "grid":
            guard let bytes = Data(base64Encoded:packet.value) else { return }
            feeding = true
            view?.feed(byteArray:Array(bytes)[...])
            observeScreen()
            feeding = false
        case "expired":
            expired = true
            invalidateControl()
            issue = packet.status ?? "Replay expired"
            finishReplay()
        case "exit":
            commandHistory.clear()
            status = "Finished (\(packet.value))"
            if !restarting { onExit?() }
        case "delta":
            guard !expired, let event = packet.delta, let view else { return }
            if position == nil { position = TerminalCursor(generation:event.generation) }
            guard position?.accept(event) == true else { expired = true; invalidateControl(); issue = "Output gap. Reconnect."; finishReplay(); return }
            feeding = true
            defer { feeding = false }
            switch event.payload {
            case .resize(let cols, let rows):
                lastResize = event.sequence
                let reading = (view as? ShellView)?.readingPosition
                view.getTerminal().resize(cols:cols,rows:rows)
                reading?.restore(in:view)
            case .output(let data):
                view.feed(byteArray:Array(data)[...])
                observeScreen()
                if generation > 0 { (view as? ShellView)?.invalidateFrame() }
            }
        default:
            if let state = packet.status {
                // Only a shell handshake or transport state can advertise
                // the input epoch. Older daemons omit it entirely.
                if packet.kind == "snapshot" || packet.kind == "state" {
                    let next = packet.requestID.flatMap { $0.isEmpty ? nil : $0 }
                    if epoch != next && hasControl { invalidateControl() }
                    epoch = next
                }
                if state != status { status = state }
                finishAgentRestartIfReady()
            }
        }
    }
    private func observeScreen() {
        let active = view?.getTerminal().isCurrentBufferAlternate == true
        if active != alternate { alternate = active; agent.terminalChanged() }
        if daemonReadiness == nil && (agent.running || agent.paused) && authenticationPrompt { agent.stop("Enter authentication directly in the terminal.") }
    }

    public func updateScrollback(_ lines:Int) { command("scrollback",String(lines)) }
    private func command(_ kind: String, _ value: String = "") {
        guard let client, generation > 0 else { return }
        let packet = TerminalPacket(kind:kind,value:value,generation:generation)
        writer.async { do { try client.command(packet) } catch { client.cancel() } }
    }
    // Freeze the confirmed question before dismantling the old composer.
    // No grants, attachments, observations or operations cross the boundary.
    public struct AgentDraft {
        public let question:String
        public let provider:String
        public let modelID:String
        public let effort:String?
        public let layout: TerminalAgentLayout
        public var height: CGFloat { layout.height }
    }
    private func composerDraft(_ question:String) -> AgentDraft {
        AgentDraft(question:question,provider:agent.provider,modelID:agent.modelID,effort:agent.effort,layout:agentLayout)
    }
    public var agentDraftForReload:AgentDraft? {
        guard let restartDraft else { return nil }
        // On Retry keep any edits the user made after a failed launch.
        return restarting ? restartDraft : composerDraft(agent.request)
    }
    public func restoreAgentDraft(_ draft:AgentDraft) {
        restartDraft = draft
        agent.provider = draft.provider
        agent.modelID = draft.modelID
        agent.effort = draft.effort
        agent.request = draft.question
        agentLayout = draft.layout
        showAgent = true
    }
    private func finishAgentRestartIfReady() {
        guard restartDraft != nil, !restarting, hasControl else { return }
        restartDraft = nil
    }
    public func restart(_ config: any ShellConfiguration, agentOffer:UUID? = nil) async {
        if let agentOffer {
            guard let offer = agent.restartOffer, offer.id == agentOffer,
                  config.id == pulseID, canOfferRestart else { return }
            restartDraft = composerDraft(offer.question)
            agent.request = offer.question
            guard canAutomate else {
                invalidateControl()
                issue = "Shell control changed. Reconnect to retry."
                return
            }
        }
        if await stop(config,restarting:true) { onRestart?() }
    }
    public func stop(_ config: any ShellConfiguration, restarting: Bool = false) async -> Bool {
        guard let session = config.terminalRecord else { return true }
        guard client != nil, generation > 0, connectedSession?.id == session.id,
              connectedSession?.secret == session.secret else {
            issue = "The shell changed. Reconnect before stopping."
            return false
        }
        config.shellWillStop(config.id)
        defer { config.shellDidStop(config.id) }
        self.restarting = restarting
        status = "Stopping"
        command("end")
        for _ in 0..<100 {
            if config.terminalRecord?.secret != session.secret { status = "Stopped"; return true }
            try? await Task.sleep(for:.milliseconds(30))
        }
        self.restarting = false
        issue = "Shell did not stop. Reconnect and retry."
        return false
    }
    public func resize(_ source: TerminalView) {
        guard generation > 0, !feeding, !expired, source.window != nil else { return }
        source.setFrameSize(source.frame.size)
        let grid = source.getTerminal()
        sizeChanged(source:source,newCols:grid.cols,newRows:grid.rows)
    }
    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard !feeding, !expired, generation > 0, newCols >= 2, newRows >= 2 else { return }
        let next = "\(min(400,newCols))x\(min(160,newRows))"
        if next != requestedDimensions {
            requestedDimensions = next
            command("resize",next)
            DispatchQueue.main.async {
                if self.requestedDimensions == next && self.dimensions != next { self.dimensions = next }
            }
        }
    }
    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        // All manual writes, including paste, drops and control sequences, converge here.
        // Approved agent writes use sendAgent and keep their own lease and cursor checks.
        guard !feeding, !expired, !data.isEmpty, !blockManualInput() else { return }
        if let offer = agent.restartOffer { agent.cancelRestart(offer.id) }
        if agent.paused { agent.stop("Keyboard control returned to you.") }
        legacyCommand = nil
        legacyPrompt = false
        if daemonReadiness == .ready { daemonReadiness = .editing }
        // The new responder can receive keys before the daemon acknowledges claim.
        if generation == 0, client != nil || pendingSession != nil {
            pendingInput.append(contentsOf:data)
            return
        }
        command("input",Data(data).base64EncodedString())
    }
    public func clipboardCopy(source: TerminalView, content: Data) {}
    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    public func setTerminalTitle(source: TerminalView, title: String) {}
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    public func scrolled(source: TerminalView, position: Double) {}
}
