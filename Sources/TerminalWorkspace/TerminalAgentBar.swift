import SwiftUI
import Combine
import TerminalCore

@MainActor public protocol TerminalAgentKeyTarget {
    func handleAgentKey(_ event: NSEvent) -> Bool
}

public struct TerminalAgentStyle {
    public var reading = Color(nsColor: .windowBackgroundColor)
    public var field = Color(nsColor: .controlBackgroundColor)
    public var rim = Color(nsColor: .separatorColor)
    public var accent = Color.accentColor
    public var font = Font.body
    public var working: () -> AnyView = { AnyView(Label("Working…", systemImage: "sparkles")) }
    public var userMessage: (String) -> AnyView = {
        AnyView(Text(verbatim: $0).textSelection(.enabled).padding(7).background(.quaternary, in: RoundedRectangle(cornerRadius: 8)))
    }
    public var reply: (String) -> AnyView = {
        AnyView(Text((try? AttributedString(markdown: $0, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString($0)).textSelection(.enabled))
    }
    public init() {}
}

#if DEBUG
struct TerminalActionMarker: NSViewRepresentable {
    let identifier: String
    final class Marker:NSView {
        override func hitTest(_ point:NSPoint) -> NSView? { nil }
    }
    func makeNSView(context:Context) -> Marker { Marker() }
    func updateNSView(_ view:Marker,context:Context) { view.identifier = .init(identifier) }
}
#endif

private extension TerminalReadiness {
    var label:String { rawValue.capitalized }
    var symbol:String {
        switch self {
        case .ready: return "checkmark.circle.fill"
        case .starting,.running: return "clock"
        case .editing: return "pencil"
        case .interactive: return "terminal"
        case .authentication: return "lock.fill"
        case .unavailable,.disconnected: return "exclamationmark.triangle"
        }
    }
}

/// Give every control in the panel an unambiguous AppKit ancestor, even when
/// multiple panes share a window or the composer is replaced by an approval.
private struct TerminalAgentPanel:NSViewRepresentable {
    let bar:TerminalAgentBar

    struct Content:View {
        let bar:TerminalAgentBar
        let environment:EnvironmentValues
        var body:some View { bar.environment(\.self,environment) }
    }
    final class Host:NSHostingView<Content>, TerminalAgentKeyTarget {
        var observation:AnyCancellable?
        override var acceptsFirstResponder:Bool { true }

        func handleAgentKey(_ event:NSEvent) -> Bool {
            let link = rootView.bar.link
            guard link.showAgent, let shell = link.view as? ShellView, shell.window === window else { return false }
            return shell.handleAgentKey(event)
        }
    }
    func makeNSView(context:Context) -> Host {
        let host = Host(rootView:Content(bar:bar,environment:context.environment))
        host.sizingOptions = []
        // Move focus before SwiftUI removes the composer. Otherwise AppKit
        // falls back to the window, losing the identity of this pane.
        host.observation = bar.agent.$running.sink { [weak host] running in
            guard running, let host, let window = host.window,
                  let editor = window.firstResponder as? NSTextView, editor.isEditable,
                  editor.isDescendant(of:host) else { return }
            window.makeFirstResponder(host)
        }
        return host
    }
    func updateNSView(_ host:Host,context:Context) {
        host.rootView = Content(bar:bar,environment:context.environment)
    }
}

public struct TerminalAgentBar: View {
    public init(link: ShellConnection, maximum: CGFloat, runsStartupCommand: Bool,
                style: TerminalAgentStyle = TerminalAgentStyle(), placement: Binding<TerminalAgentPlacement>? = nil,
                path: @escaping (String) -> String?,
                options: @escaping () -> AnyView, restart: @escaping (UUID) -> Void) {
        self.link = link
        self.agent = link.agent
        self.maximum = maximum
        self.placement = placement
        self.runsStartupCommand = runsStartupCommand
        self.style = style
        self.path = path
        self.options = options
        self.restart = restart
    }
    let style: TerminalAgentStyle
    @ObservedObject var link:ShellConnection
    @ObservedObject var agent:TerminalAgent
    let path: (String) -> String?
    let options: () -> AnyView
    let maximum:CGFloat
    let placement: Binding<TerminalAgentPlacement>?
    let runsStartupCommand:Bool
    let restart:(UUID) -> Void
    @State private var choosing = false
    @State private var showingPermissions = false
    @FocusState private var composing:Bool

    private var minimum:CGFloat { min(maximum,150) }
    private var stopping:Bool { link.status == "Stopping" && link.issue.isEmpty }
    private var height:CGFloat? { placement == nil ? min(maximum,max(minimum,link.agentHeight)) : nil }
    private func resize(_ value:CGFloat) { link.agentHeight = min(maximum,max(minimum,value)) }

    public var panel:some View { TerminalAgentPanel(bar:self).frame(height:height) }

    public var body:some View {
        VStack(alignment:.leading,spacing:5) {
            if let height { AgentDivider(extent: height, resize: resize) }
            header.padding(.horizontal,8)
            transcript
            if stopping {
                Text("Stopping shell…").foregroundStyle(.secondary).padding(.horizontal,8).padding(.bottom,6)
            } else if agent.restartOffer == nil && agent.limitRequest == nil {
                footer.padding(.horizontal,8).padding(.bottom,6)
            }
        }
        .frame(height:height).background(style.reading)
        .task {
            await Task.yield()
            if !Task.isCancelled, !agent.running, !agent.paused, link.showAgent,
               (link.view as? ShellView)?.wantsFocus == true { composing = true }
        }
        .onChange(of:composing) { _,focused in
            if focused { (link.view as? ShellView)?.focused() }
        }
    }

    private var header:some View {
        HStack(spacing:8) {
            if agent.provider.isEmpty {
                ViewThatFits(in: .horizontal) {
                    Label("Terminal Agent", systemImage: "sparkles").fixedSize()
                    Label("Agent", systemImage: "sparkles").fixedSize()
                    Label("Terminal Agent", systemImage: "sparkles").labelStyle(.iconOnly)
                }.font(.headline)
            } else {
                Button { choosing.toggle() } label: {
                    Label(agent.provider,systemImage:"sparkles").font(.headline).fixedSize()
                }.popover(isPresented:$choosing) {
                    VStack(alignment: .trailing, spacing: 0) {
                        options()
                        Button("Done") { choosing = false }
                            .buttonStyle(.borderedProminent)
                            #if DEBUG
                            .background(TerminalActionMarker(identifier: "terminal-agent-options-done"))
                            #endif
                            .padding([.horizontal, .bottom])
                    }
                }.disabled(agent.running || agent.paused || agent.restartOffer != nil || stopping)
                    .help("Terminal Agent provider, model and thinking")
            }
            let state = link.readiness
            if agent.working {
                style.working()
                    .lineLimit(1).layoutPriority(1).accessibilityLabel(agent.provider+" is working")
                    #if DEBUG
                    .background(TerminalActionMarker(identifier:"terminal-agent-working"))
                    #endif
            } else if agent.paused || agent.running {
                let title = agent.paused ? "Paused" : "Needs input"
                let label = Label(title,systemImage:agent.paused ? "pause.circle" : "hand.raised")
                ViewThatFits(in:.horizontal) {
                    label.fixedSize()
                    Text(title).font(.caption).fixedSize()
                    label.labelStyle(.iconOnly)
                }.font(.callout).foregroundStyle(.secondary).layoutPriority(1).help(title)
            } else if state == .unavailable && link.canOfferRestart && agent.restartOffer == nil {
                Button {
                    let previous = agent.entries.last { $0.role == .user }?.text ?? ""
                    agent.offerRestart(for:agent.request.isEmpty ? previous : agent.request)
                } label: {
                    Label("Review shell restart",systemImage:state.symbol).labelStyle(.iconOnly)
                }.help("Review the option to restart this shell")
            } else if state != .ready && state != .unavailable {
                Label(state.label,systemImage:state.symbol)
                    .font(.callout).lineLimit(1).foregroundStyle(.secondary)
                    .help(state.label)
            }
            Spacer(minLength:0)
            Button { showingPermissions.toggle() } label: {
                HStack(spacing:4) {
                    Image(systemName:agent.permissions.isEmpty ? "lock.shield" : "checkmark.shield.fill")
                    ViewThatFits(in:.horizontal) {
                        Text("Session permissions").fixedSize()
                        Text("Permissions").fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                    if !agent.permissions.isEmpty { Text(String(agent.permissions.count)).monospacedDigit() }
                }
            }.layoutPriority(-1).accessibilityLabel("Session permissions").help("Session permissions")
                #if DEBUG
                .background(TerminalActionMarker(identifier:"terminal-agent-permissions"))
                #endif
                .popover(isPresented:$showingPermissions) { TerminalPermissions(style:style, agent:agent) }
            if let placement {
                Menu {
                    Picker("Panel position", selection: placement) {
                        Label("Dock Left", systemImage: "sidebar.left").tag(TerminalAgentPlacement.left)
                        Label("Dock Right", systemImage: "sidebar.right").tag(TerminalAgentPlacement.right)
                        Label("Dock Bottom", systemImage: "rectangle.bottomthird.inset.filled").tag(TerminalAgentPlacement.bottom)
                    }.pickerStyle(.inline)
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Agent panel position")
                .help("Dock the agent to the left, right or bottom. Narrow panes use the bottom.")
                #if DEBUG
                .background(TerminalActionMarker(identifier:"terminal-agent-placement"))
                #endif
            }
            Button("Hide",systemImage:"chevron.down") { link.toggleAgent() }.labelStyle(.iconOnly).help("Hide Terminal Agent")
        }
    }

    private var transcript:some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment:.leading,spacing:8) {
                    if agent.provider.isEmpty && agent.restartOffer == nil {
                        Text("Choose an agent").font(.headline)
                        ViewThatFits(in: .horizontal) {
                            HStack { providerButtons }.fixedSize()
                            HStack(spacing: 4) { providerButtons }.controlSize(.small).fixedSize()
                            VStack(alignment: .leading) { providerButtons }
                        }.buttonStyle(.bordered).disabled(stopping)
                    } else if agent.entries.isEmpty && agent.restartOffer == nil {
                        Text("Ask a question or attach a selection or command with Explain. Shell access requires your permission.")
                            .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    ForEach(agent.entries) { entry in
                        switch entry.role {
                        case .user:
                            style.userMessage(entry.text)
                        case .assistant:
                            style.reply(entry.text)
                        case .attachment:
                            DisclosureGroup("Attached context") {
                                Text(verbatim:entry.text).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                            }
                        case .operation,.notice:
                            Text(verbatim:entry.text).font(.system(.callout,design:entry.role == .operation ? .monospaced : .default))
                                .foregroundStyle(.primary.opacity(0.8)).textSelection(.enabled)
                        }
                    }
                    if let proposal = agent.proposal { approval(proposal) }
                    if let card = agent.limitRequest { limitCard(card) }
                    if let offer = agent.restartOffer {
                        if agent.entries.isEmpty {
                            style.userMessage(offer.question)
                        }
                        restartWarning(offer)
                    }
                    Color.clear.frame(height:1).id("end")
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,8)
            }
            .onChange(of:agent.entries.last?.id,initial:true) { _,_ in
                if !agent.provider.isEmpty { proxy.scrollTo("end",anchor:.bottom) }
            }
            .onChange(of:agent.proposal?.id) { _,next in if next != nil { proxy.scrollTo("end",anchor:.bottom) } }
            .onChange(of:agent.limitRequest?.id) { _,next in if next != nil { proxy.scrollTo("end",anchor:.bottom) } }
            .onChange(of:agent.restartOffer?.id) { _,next in if next != nil { proxy.scrollTo("end",anchor:.bottom) } }
        }
    }

    private func limitCard(_ card:TerminalAgent.LimitRequest) -> some View {
        let steps = card.limit == .steps
        return VStack(alignment:.leading,spacing:6) {
            Label(steps ? "Step limit reached" : "Time limit reached",systemImage:"pause.circle").font(.headline)
            Text(agent.provider + (steps ? " has used 24 steps and needs more to continue." : " has used 3 minutes of active execution time."))
                .fixedSize(horizontal:false,vertical:true)
            let choices = Group {
                Button(steps ? "Continue +24 steps" : "Continue +3 minutes") { agent.decideLimit(card.id,.more) }
                    #if DEBUG
                    .background(TerminalActionMarker(identifier:"terminal-continue-limit"))
                    #endif
                if steps {
                    Button("Unlimited for session") { agent.decideLimit(card.id,.unlimited) }
                        .help("Remove the step limit for this pane until you restore it or the session ends.")
                }
                Button("Stop") { agent.decideLimit(card.id,.stop) }
                    .help("Stop the agent and leave running shell commands alone.")
            }.buttonStyle(.bordered)
            ViewThatFits(in:.horizontal) {
                HStack { choices }.fixedSize()
                VStack(alignment:.leading) { choices }
            }
        }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
            .background(style.field,in:RoundedRectangle(cornerRadius:9))
            .overlay { RoundedRectangle(cornerRadius:9).strokeBorder(style.accent.opacity(0.6)) }
            .id(card.id)
    }

    private func restartWarning(_ offer:TerminalAgent.RestartOffer) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Label("Shell integration needs updating",systemImage:"exclamationmark.triangle").font(.headline)
            Text("Restart this shell to enable reliable agent commands.")
            Text("Restarting will end all running work in this pane.").fontWeight(.medium)
            if runsStartupCommand { Text("The configured startup command will run again.") }
            Text("After restart, you can resend your question. Choose Cancel to keep chatting and reviewing output in this shell.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { agent.cancelRestart(offer.id) }
                    #if DEBUG
                    .background(TerminalActionMarker(identifier:"terminal-cancel-restart"))
                    #endif
                Button("Restart Shell",role:.destructive) { restart(offer.id) }
                    #if DEBUG
                    .background(TerminalActionMarker(identifier:"terminal-restart-shell"))
                    #endif
            }.buttonStyle(.bordered)
        }.fixedSize(horizontal:false,vertical:true)
            .padding(10).frame(maxWidth:.infinity,alignment:.leading)
            .background(style.field,in:RoundedRectangle(cornerRadius:9))
            .overlay { RoundedRectangle(cornerRadius:9).strokeBorder(style.rim) }
    }

    private func approval(_ proposal:TerminalAgent.Proposal) -> some View {
        let operation = proposal.operation
        let command = operation.action == .result ? link.recent.first(where:{ $0.id?.uuidString == operation.value })?.command : nil
        let detail = [operation.detail,command.map { TerminalAgent.filtered($0) } ?? ""].filter { !$0.isEmpty }.joined(separator:"\n")
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Label(proposal.permission.rawValue,systemImage:"lock.shield").font(.headline)
                if operation.action == .execute {
                    Label("With Return",systemImage:"return").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(verbatim:proposal.purpose).textSelection(.enabled)
            if !detail.isEmpty {
                Text(verbatim:detail).font(.system(.body,design:.monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true)
                    .padding(6).frame(maxWidth:.infinity,alignment:.leading)
                    .background(style.reading,in:RoundedRectangle(cornerRadius:5))
            }
            let choices = Group {
                Button("Allow once") { agent.decide(proposal.id,.once) }
                    #if DEBUG
                    .background(TerminalActionMarker(identifier:"terminal-allow-once"))
                    #endif
                Button("Allow for session") { agent.decide(proposal.id,.session) }
                Button("Deny") { agent.decide(proposal.id,.deny) }
            }.buttonStyle(.bordered)
            ViewThatFits(in:.horizontal) {
                HStack { choices }.fixedSize()
                VStack(alignment:.leading) { choices }
            }
        }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
            .background(style.field,in:RoundedRectangle(cornerRadius:9))
            .overlay { RoundedRectangle(cornerRadius:9).strokeBorder(style.accent.opacity(0.6)) }
            .id(proposal.id)
    }

    private var providerButtons: some View {
        ForEach(agent.providerChoices, id: \.self) { name in
            Button(name) {
                agent.provider = name
                choosing = true
            }
                #if DEBUG
                .background(TerminalActionMarker(identifier: "terminal-agent-choose-" + name))
                #endif
        }
    }

    private func send() {
        guard !agent.running, !agent.provider.isEmpty else { return }
        agent.run(link,path:path(agent.provider))
    }

    private func duration(_ value:Duration,roundUp:Bool = false) -> String {
        let parts = max(.zero,value).components
        let seconds = parts.seconds + (roundUp && parts.attoseconds > 0 ? 1 : 0)
        return "\(seconds/60)m \(seconds%60)s"
    }

    private var progress:some View {
        TimelineView(.periodic(from:.now,by:1)) { _ in
            let steps = agent.stepsLeft.map { $0 == 1 ? "1 step remaining" : "\($0) steps remaining" } ?? "Unlimited steps"
            let remaining = steps + " · " + duration(agent.remainingTime,roundUp:true) + " active time left"
            let info = VStack(alignment:.leading,spacing:2) {
                if let start = agent.commandStarted, !agent.paused {
                    Label("Command running · " + duration(start.duration(to:agent.now())),systemImage:"clock")
                } else if !agent.paused && !agent.status.isEmpty {
                    Text(agent.status)
                }
                Text(remaining).font(.caption)
            }.foregroundStyle(.secondary).monospacedDigit()
            let controls = HStack {
                if agent.running { Button("Pause") { agent.pause() } }
                else { Button("Resume",action:send) }
                Button("Stop") { agent.stop() }
            }.fixedSize()
            ViewThatFits(in:.horizontal) {
                HStack { info.fixedSize(); Spacer(); controls }
                VStack(alignment:.leading,spacing:3) {
                    info
                    HStack { Spacer(); controls }
                }
            }
        }
    }

    private var footer:some View {
        VStack(alignment:.leading,spacing:4) {
            if agent.running || agent.paused {
                progress
            } else {
                if !agent.status.isEmpty { Text(agent.status).font(.caption).foregroundStyle(.secondary) }
                if let attachment = agent.attachment {
                    HStack {
                        Label(attachment.label,systemImage:"paperclip").lineLimit(1)
                        Spacer()
                        Button("Clear") { agent.attachment = nil }
                    }
                }
                HStack(alignment:.bottom) {
                    TextField(agent.provider.isEmpty ? "Ask a question…" : "Ask "+agent.provider+"…",text:$agent.request,axis:.vertical)
                        .textFieldStyle(.plain).font(style.font).lineLimit(1...4)
                        .focused($composing).onSubmit(send).padding(.vertical,4)
                        .padding(.horizontal,9).frame(maxWidth:.infinity,minHeight:27,alignment:.leading)
                        .background(style.field,in:RoundedRectangle(cornerRadius:6))
                        .overlay { RoundedRectangle(cornerRadius:6).strokeBorder(composing ? style.accent : style.rim,lineWidth:composing ? 2 : 1).allowsHitTesting(false) }
                    Button("Send",systemImage:"arrow.up.circle.fill",action:send)
                        .labelStyle(.iconOnly).font(.title2).help("Send")
                        .disabled(agent.provider.isEmpty || !link.hasControl || agent.request.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct TerminalPermissions:View {
    let style: TerminalAgentStyle
    @ObservedObject var agent:TerminalAgent
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Session permissions").font(.headline)
            if agent.stepsLeft == nil {
                Divider()
                Text("Unlimited steps").fontWeight(.medium)
                Text("Active time and permissions still apply.").font(.caption).foregroundStyle(.secondary)
                Button("Restore 24-step limit") { agent.restoreStepLimit() }
                    #if DEBUG
                    .background(TerminalActionMarker(identifier:"terminal-restore-limit"))
                    #endif
            }
            Divider()
            ForEach(TerminalOperation.Permission.allCases,id:\.self) { permission in
                let granted = agent.permissions.contains(permission)
                HStack {
                    Image(systemName:granted ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(granted ? style.accent : Color.secondary)
                        .accessibilityLabel(granted ? "Allowed" : "Ask each time")
                        .help(granted ? "Allowed" : "Ask each time")
                    Text(permission.rawValue)
                    Spacer()
                    if granted {
                        Button("Revoke "+permission.rawValue,systemImage:"xmark.circle") {
                            agent.revoke(permission)
                        }.labelStyle(.iconOnly).help("Revoke "+permission.rawValue)
                            #if DEBUG
                            .background(TerminalActionMarker(identifier:"terminal-revoke-"+permission.rawValue))
                            #endif
                    }
                }
            }
            Divider()
            Button("Revoke all permissions") { agent.revokeAll() }.disabled(agent.permissions.isEmpty)
                #if DEBUG
                .background(TerminalActionMarker(identifier:"terminal-revoke-all"))
                #endif
        }.padding().frame(width:265).background(style.reading)
    }
}
