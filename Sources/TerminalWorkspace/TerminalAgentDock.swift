import SwiftUI
import TerminalCore

/// Temporary constraints must never replace the user's preferred size or side.
struct AgentDockGeometry {
    let placement: TerminalAgentPlacement
    let extent: CGFloat
    let range: ClosedRange<CGFloat>

    init(_ layout: TerminalAgentLayout, in size: CGSize) {
        let minimumSide: CGFloat = 300
        let maximumSide = size.width - 360
        if layout.placement != .bottom, maximumSide >= minimumSide {
            placement = layout.placement
            range = minimumSide...maximumSide
            extent = min(maximumSide, max(minimumSide, layout.width))
        } else {
            placement = .bottom
            let maximum = min(max(0, size.height), max(100, size.height - 65))
            range = min(150, maximum)...maximum
            extent = min(maximum, max(range.lowerBound, layout.height))
        }
    }
}

/// Keep both hosts in stable positions in the SwiftUI hierarchy. Reparenting
/// the shell or the conversation during a resize loses focus and scroll state.
public struct TerminalAgentDock<Shell: View, Panel: View>: View {
    @ObservedObject private var link: ShellConnection
    @Binding private var saved: TerminalAgentLayout?
    private let shell: Shell
    private let panel: (Binding<TerminalAgentPlacement>) -> Panel

    public init(link: ShellConnection, saved: Binding<TerminalAgentLayout?>,
                @ViewBuilder shell: () -> Shell,
                @ViewBuilder panel: @escaping (Binding<TerminalAgentPlacement>) -> Panel) {
        self.link = link
        _saved = saved
        self.shell = shell()
        self.panel = panel
    }

    private func save() {
        if saved != link.agentLayout { saved = link.agentLayout }
    }

    private var placement: Binding<TerminalAgentPlacement> {
        Binding(get: { link.agentLayout.placement }, set: { next in
            link.agentLayout.placement = next
            save()
        })
    }

    public var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let dock = AgentDockGeometry(link.agentLayout, in: size)
            let bottom = dock.placement == .bottom
            let left = dock.placement == .left
            let extent = link.showAgent ? dock.extent : 0
            let width = bottom ? size.width : extent
            let height = bottom ? extent : size.height
            ZStack(alignment: .topLeading) {
                shell
                    .frame(width: bottom ? width : size.width - extent, height: bottom ? size.height - extent : height)
                    .offset(x: left ? extent : 0)
                if link.showAgent {
                    panel(placement)
                        .padding(bottom ? .top : left ? .trailing : .leading, 8)
                        .frame(width: width, height: height)
                        .overlay(alignment: bottom ? .top : left ? .trailing : .leading) {
                            AgentDivider(placement: dock.placement, extent: extent, resize: { value in
                                let next = min(dock.range.upperBound, max(dock.range.lowerBound, value))
                                if bottom { link.agentLayout.height = next }
                                else { link.agentLayout.width = next }
                            }, commit: save)
                        }
                        .offset(x: left ? 0 : size.width - width, y: size.height - height)
                }
            }
        }
        .onChange(of: saved, initial: true) { _, value in
            if let value, link.agentLayout != value { link.agentLayout = value }
        }
    }
}

struct AgentDivider: View {
    var placement: TerminalAgentPlacement = .bottom
    let extent: CGFloat
    let resize: (CGFloat) -> Void
    var commit: () -> Void = {}

    var body: some View {
        let bottom = placement == .bottom
        Handle(placement: placement, extent: extent, resize: resize, commit: commit)
            .frame(width: bottom ? nil : 8, height: bottom ? 8 : nil)
            .background { Rectangle().fill(.separator).frame(width: bottom ? nil : 1, height: bottom ? 1 : nil) }
            .accessibilityElement()
            .accessibilityLabel(bottom ? "Conversation height" : "Conversation width")
            .accessibilityValue("\(Int(extent)) points")
            .accessibilityAdjustableAction {
                resize(extent + ($0 == .increment ? 30 : -30))
                commit()
            }
            .help("Drag to resize the conversation")
    }

    // Mouse positions are measured in the window because the divider moves.
    private struct Handle: NSViewRepresentable {
        let placement: TerminalAgentPlacement
        let extent: CGFloat
        let resize: (CGFloat) -> Void
        let commit: () -> Void

        func makeNSView(context: Context) -> Grip {
            let view = Grip()
            view.identifier = .init("terminal-agent-divider")
            return view
        }
        func updateNSView(_ view: Grip, context: Context) {
            if view.handle?.placement != placement {
                view.start = nil
                view.window?.invalidateCursorRects(for: view)
            }
            view.handle = self
        }

        final class Grip: NSView {
            var handle: Handle?
            var start: CGFloat?
            override func resetCursorRects() {
                addCursorRect(bounds, cursor: handle?.placement == .bottom ? .resizeUpDown : .resizeLeftRight)
            }
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            private func coordinate(_ event: NSEvent) -> CGFloat {
                let point = event.locationInWindow
                switch handle?.placement {
                case .left: return point.x
                case .right: return -point.x
                default: return point.y
                }
            }
            override func mouseDown(with event: NSEvent) {
                if let handle { start = handle.extent - coordinate(event) }
            }
            override func mouseDragged(with event: NSEvent) {
                if let start { handle?.resize(start + coordinate(event)) }
            }
            override func mouseUp(with event: NSEvent) {
                if start != nil { handle?.commit() }
                start = nil
            }
        }
    }
}
