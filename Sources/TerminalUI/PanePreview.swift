import SwiftUI
import SwiftTerm
import TerminalCore

/// A read-only replay depends on both the grid and the resolved appearance.
/// A palette can change without changing its name or producing shell output.
public struct PanePreviewKey: Hashable {
    private let frame: TerminalFrame
    private let style: PaneStyle?

    public init(frame: TerminalFrame, style: PaneStyle?) {
        self.frame = frame
        self.style = style
    }
}

public struct PanePreview: NSViewRepresentable {
    public let terminal: TerminalView

    public init(frame: TerminalFrame, style: PaneStyle?, points: CGFloat = 14,
                fallback: (TerminalView) -> Void = { _ in }) {
        terminal = TerminalView(frame:NSRect(x:0,y:0,width:640,height:360),
                                font:style?.profile.font ?? .monospacedSystemFont(ofSize:points,weight:.regular))
        // SwiftTerm reserves width even for an overlay scrollbar unless hidden.
        terminal.subviews.compactMap { $0 as? NSScroller }.forEach { $0.isHidden = true }
        terminal.getTerminal().resize(cols:frame.columns,rows:frame.rows)
        terminal.frame = terminal.getOptimalFrameSize()
        if let pane = style { pane.apply(to:terminal) }
        else { fallback(terminal) }
        terminal.feed(text:frame.drawing)
        // A replay can contain its own cursor-style escape sequence.
        terminal.getTerminal().setCursorStyle(.steadyBlock)
    }
    public func makeNSView(context:Context) -> TerminalView { terminal }
    public func updateNSView(_ view:TerminalView,context:Context) {}
}
