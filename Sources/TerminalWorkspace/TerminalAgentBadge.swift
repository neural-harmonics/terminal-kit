import SwiftUI

/// Lives in the pane caption, independently of the conversation's visibility.
public struct TerminalAgentBadge: View {
    @ObservedObject private var agent: TerminalAgent
    @ObservedObject private var link: ShellConnection
    private let compact: Bool
    @State private var showing = false
    @State private var highlight = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(link: ShellConnection, compact: Bool = false) {
        self.link = link
        agent = link.agent
        self.compact = compact
    }

    private var title: String {
        if agent.proposal != nil { return "Needs approval" }
        if agent.limitRequest != nil { return "Needs input" }
        return "Agent control"
    }

    public var body: some View {
        if let request = agent.controlID {
            Button { showing.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                    if !compact {
                        ViewThatFits(in: .horizontal) {
                            Text(title).lineLimit(1).fixedSize()
                            EmptyView()
                        }
                    }
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 6).frame(height: 20)
                .background(Color.orange.opacity(highlight ? 0.42 : 0.14), in: Capsule())
                .overlay { Capsule().strokeBorder(Color.orange.opacity(highlight ? 1 : 0.4)) }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlight)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title + ". Terminal input locked")
            .help("Keyboard input is blocked while the agent runs. Click to take control.")
            #if DEBUG
            .background(TerminalActionMarker(identifier: "terminal-agent-lock"))
            #endif
            .onReceive(link.blockedInput) { highlight = true }
            .task(id: highlight) {
                guard highlight else { return }
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { highlight = false }
            }
            .onDisappear { showing = false; highlight = false }
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Agent controls this terminal", systemImage: "lock.fill").font(.headline)
                    Text("Keyboard input is blocked while the agent works. Taking control stops the agent. Commands already running may continue.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if !link.showAgent {
                            Button("Show Agent") {
                                showing = false
                                guard agent.controlID == request else { return }
                                (link.view as? ShellView)?.focused()
                                link.showAgent = true
                            }
                        }
                        Spacer()
                        Button("Take control") {
                            showing = false
                            guard agent.controlID == request else { return }
                            link.takeControl()
                        }
                        #if DEBUG
                        .background(TerminalActionMarker(identifier: "terminal-agent-take-control"))
                        #endif
                    }.buttonStyle(.bordered)
                }.padding(14).frame(width: 274)
            }
        }
    }
}
