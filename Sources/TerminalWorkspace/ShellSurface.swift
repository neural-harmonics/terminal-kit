import Combine
import SwiftUI
import SwiftTerm
import MetalKit
import AgentProviders
import TerminalCore
import TerminalRuntime
import TerminalUI

public enum TerminalAction: Equatable {
    case split(right:Bool), closeSplit, saveLayout, settings, focus(UInt16), agent
}

public final class ShellView: TerminalView, TerminalAgentKeyTarget {
    public var zoom: (Int) -> Void = { _ in }
    public var closePane: () -> Void = {}
    public var paneAction: (TerminalAction) -> Void = { _ in }
    public var focused: () -> Void = {}
    public var attached: (ShellView) -> Void = { _ in }
    public var wantsFocus = true {
        didSet {
            if wantsFocus != oldValue { refreshCaretFocus() }
        }
    }
    public var paneStyle: PaneStyle?

    // A live pane keeps its emulator during a move. Anchor to the line being
    // read, since viewport height and wrapping change the scroll percentage.
    public struct ReadingPosition {
        let line: BufferLine
        let absoluteRow: Int
        let columns: Int

        public func restore(in view:TerminalView) {
            guard view.canScroll else { return }
            let grid = view.getTerminal()
            var row = max(0,absoluteRow - grid.buffer.totalLinesTrimmed)
            if grid.cols != columns, grid.bufferLine(atRow:row) !== line {
                // Reflow can insert or remove wrapped continuation rows above
                // this line. A trimmed line may no longer exist.
                var index = row
                let delta = grid.cols < columns ? 1 : -1
                while let candidate = grid.bufferLine(atRow:index) {
                    if candidate === line { row = index; break }
                    index += delta
                }
            }
            view.scrollTo(row:row,notifyAccessibility:false)
        }
    }
    public var readingPosition: ReadingPosition? {
        guard let grid = terminal, (terminalDelegate as? ShellConnection)?.replaying == false,
              canScroll, scrollPosition < 1 else { return nil }
        let row = grid.getTopVisibleRow()
        guard let line = grid.bufferLine(atRow:row) else { return nil }
        return ReadingPosition(line:line,absoluteRow:row + grid.buffer.totalLinesTrimmed,columns:grid.cols)
    }
    public override func setFrameSize(_ newSize:NSSize) {
        let reading = readingPosition
        super.setFrameSize(newSize)
        reading?.restore(in:self)
    }
    // Both SwiftTerm renderers use hasFocus for the steady, outlined caret.
    // A retained shell can remain selected while a text field owns the keyboard.
    public override var hasFocus: Bool {
        get { wantsFocus && super.hasFocus && window?.firstResponder === self && !isHiddenOrHasHiddenAncestor }
        set { super.hasFocus = newValue }
    }
    private func refreshCaretFocus() {
        super.hasFocus = window?.firstResponder === self
    }
    public func shellDidFocus() {
        focused()
        refreshCaretFocus()
    }
    public override func cursorStyleChanged(source:Terminal,newStyle:CursorStyle) {
        // DECSCUSR can change the shape, but cannot override a no-blink profile.
        if paneStyle?.profile.blink == false {
            switch newStyle {
            case .blinkBlock: source.setCursorStyle(.steadyBlock); return
            case .blinkBar: source.setCursorStyle(.steadyBar); return
            case .blinkUnderline: source.setCursorStyle(.steadyUnderline); return
            default: break
            }
        }
        super.cursorStyleChanged(source:source,newStyle:newStyle)
    }
    // Prevent an IME from retaining protected text and committing it after the run ends.
    public override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if (terminalDelegate as? ShellConnection)?.blockManualInput() == true {
            inputContext?.discardMarkedText()
            unmarkText()
            return
        }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        guard (terminalDelegate as? ShellConnection)?.blockManualInput() != true else { return }
        super.insertText(string, replacementRange: replacementRange)
    }

    public override func paste(_ sender: Any) {
        guard (terminalDelegate as? ShellConnection)?.blockManualInput() != true else { return }
        super.paste(sender)
    }

    public override func mouseDown(with event:NSEvent) {
        // The Metal subview may forward a click without moving first responder.
        if let window, window.firstResponder === self || window.makeFirstResponder(self) {
            focused()
        }
        super.mouseDown(with:event)
    }
    public var paneMenu: ((ShellView) -> NSMenu?)?
    public override func menu(for event:NSEvent) -> NSMenu? { paneMenu?(self) ?? super.menu(for:event) }

    public var finder: TerminalFind? { (terminalDelegate as? ShellConnection)?.finder }
    public var shortcut: (NSEvent) -> ShellShortcut? = ShellShortcut.standard
    public var newTerminal: () -> Void = {}

    public func findText(_ action:NSFindPanelAction = .showFindPanel) {
        switch action {
        case .next: finder?.navigate(previous:false)
        case .previous: finder?.navigate(previous:true)
        case .showFindPanel, .setFindString: finder?.open(useSelection:action == .setFindString)
        default: break
        }
    }
    public override func performFindPanelAction(_ sender:Any?) {
        if let item = sender as? NSMenuItem, let tag = UInt(exactly:item.tag),
           let action = NSFindPanelAction(rawValue:tag) { findText(action) }
    }
    public override func performTextFinderAction(_ sender:Any?) {
        guard let item = sender as? NSMenuItem else { return }
        switch NSTextFinder.Action(rawValue:item.tag) {
        case .nextMatch: findText(.next)
        case .previousMatch: findText(.previous)
        case .setSearchString: findText(.setFindString)
        case .showFindInterface: findText()
        case .hideFindInterface: finder?.close()
        default: break
        }
    }

    public func handleAgentKey(_ event:NSEvent) -> Bool {
        guard shortcut(event) == .terminalAgent else { return false }
        if !event.isARepeat {
            focused()
            paneAction(.agent)
        }
        return true
    }

    public func handleShellKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.control,.command,.option,.shift])
        if event.keyCode == 53 && flags.isEmpty {
            if finder?.visible == true { finder?.close(); return true }
            terminalDelegate?.send(source:self,data:[UInt8(27)][...])
            return true
        }
        guard let action = shortcut(event) else { return false }
        switch action {
        case .zoomIn: zoom(1)
        case .zoomOut: zoom(-1)
        case .zoomReset: zoom(0)
        case .findNext: findText(.next)
        case .findPrevious: findText(.previous)
        case .splitRight, .splitDown: if !event.isARepeat { paneAction(.split(right:action == .splitRight)) }
        case .closeSplit: if !event.isARepeat { paneAction(.closeSplit) }
        case .closePane: if !event.isARepeat { closePane() }
        case .focusLeft: paneAction(.focus(123))
        case .focusRight: paneAction(.focus(124))
        case .focusDown: paneAction(.focus(125))
        case .focusUp: paneAction(.focus(126))
        case .newTerminal: if !event.isARepeat { newTerminal() }
        case .saveLayout: paneAction(.saveLayout)
        case .terminalSettings: paneAction(.settings)
        case .selectAll: selectAll(self)
        case .find: findText()
        case .copy: copy(self)
        case .paste: paste(self)
        case .clear: feed(text:"\u{1b}[2J\u{1b}[H"); getTerminal().clearScrollback()
        case .scrollTop: scroll(toPosition:0)
        case .scrollBottom: scroll(toPosition:1)
        default: return false
        }
        return true
    }
    private weak var metal: MTKView?
    public func invalidateFrame() {
        // Let AppKit coalesce bursts without waiting for SwiftTerm's next timer.
        if let metal, window?.isVisible == true {
            metal.setNeedsDisplay(metal.bounds)
        }
    }
    @objc private func visibilityChanged() {
        guard let window, let link = terminalDelegate as? ShellConnection else { return }
        let visible = !isHiddenOrHasHiddenAncestor && !window.isMiniaturized && window.isVisible
        if visible == isUsingMetalRenderer { return }
        do {
            metalBufferingMode = .perRowPersistent
            try setUseMetal(visible)
            metal = subviews.compactMap { $0 as? MTKView }.first
            if visible { link.renderer = isUsingMetalRenderer ? "Metal" : "CoreGraphics · Metal inactive" }
        } catch { link.renderer = "CoreGraphics · " + error.localizedDescription }
    }
    public override func viewDidHide() { super.viewDidHide(); refreshCaretFocus(); visibilityChanged() }
    public override func viewDidUnhide() { super.viewDidUnhide(); refreshCaretFocus(); visibilityChanged() }
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshCaretFocus()
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification,NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification,NSWindow.didBecomeKeyNotification] {
            center.removeObserver(self,name:name,object:nil)
            if let window { center.addObserver(self,selector:#selector(visibilityChanged),name:name,object:window) }
        }
        guard window != nil else { try? setUseMetal(false); return }
        attached(self)
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if wantsFocus { window.makeFirstResponder(self) }
            visibilityChanged()
        }
    }
}

// SwiftUI may destroy both child hosts when a split collapses. Keep the
// emulator and the live connection together and only replace their mount.
@MainActor public final class PaneRuntime {
    public let link: ShellConnection
    public init(registry: ProviderRegistry = .shared) { link = ShellConnection(registry: registry) }
    public var view:ShellView?
    public var task:Task<Void,Never>?
    public var observation:AnyCancellable?
}

public struct ShellSurface: NSViewRepresentable {
    public let link: ShellConnection
    public let points: Int
    public let zoom: (Int) -> Void
    public let close: () -> Void
    public var attached: (ShellView) -> Void = { _ in }
    public var wantsFocus = true
    public var focused: () -> Void = {}
    public var paneAction: (TerminalAction) -> Void = { _ in }
    public var paneMenu: ((ShellView) -> NSMenu?)?
    public var runtime:PaneRuntime?
    public var style:PaneStyle?

    public init(link: ShellConnection, points: Int, zoom: @escaping (Int) -> Void, close: @escaping () -> Void,
                attached: @escaping (ShellView) -> Void = { _ in }, wantsFocus: Bool = true,
                focused: @escaping () -> Void = {}, paneAction: @escaping (TerminalAction) -> Void = { _ in },
                paneMenu: ((ShellView) -> NSMenu?)? = nil, runtime: PaneRuntime? = nil, style: PaneStyle? = nil) {
        self.link = link
        self.points = points
        self.zoom = zoom
        self.close = close
        self.attached = attached
        self.wantsFocus = wantsFocus
        self.focused = focused
        self.paneAction = paneAction
        self.paneMenu = paneMenu
        self.runtime = runtime
        self.style = style
    }

    public final class Mount:NSView {
        public let shell:ShellView
        public private(set) var cover:NSView?
        public init(_ view:ShellView) {
            shell = view
            super.init(frame:view.frame)
            guard (view.terminalDelegate as? ShellConnection)?.replaying == true else { return }
            let cover = NSView(frame:bounds)
            cover.wantsLayer = true
            cover.layer?.backgroundColor = view.nativeBackgroundColor.cgColor
            cover.autoresizingMask = [.width,.height]
            addSubview(cover)
            self.cover = cover
            DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { [weak cover] in
                guard let cover, cover.window != nil else { return }
                let spinner = NSProgressIndicator()
                spinner.style = .spinning
                spinner.controlSize = .small
                spinner.sizeToFit()
                spinner.frame.origin = NSPoint(x:cover.bounds.midX-spinner.frame.width/2,y:cover.bounds.midY-spinner.frame.height/2)
                spinner.autoresizingMask = [.minXMargin,.maxXMargin,.minYMargin,.maxYMargin]
                spinner.setAccessibilityLabel("Restoring terminal history")
                cover.addSubview(spinner)
                spinner.startAnimation(nil)
            }
        }
        func reveal() {
            cover?.removeFromSuperview()
            cover = nil
        }
        public required init?(coder:NSCoder) { nil }
        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, shell.superview !== self else { return }
            shell.removeFromSuperview()
            shell.frame = bounds
            shell.autoresizingMask = [.width,.height]
            addSubview(shell,positioned:.below,relativeTo:cover)
            if (shell.terminalDelegate as? ShellConnection)?.replaying != true { reveal() }
        }
    }
    /// Prepare the same emulator for an offscreen local shell and its later SwiftUI mount.
    @discardableResult public func prepareView() -> ShellView {
        let view = runtime?.view ?? ShellView(frame:NSRect(x:0,y:0,width:640,height:360),
            font:style?.profile.font ?? .monospacedSystemFont(ofSize:CGFloat(points),weight:.regular))
        if runtime?.view == nil {
            view.nativeForegroundColor = .init(white:0.9,alpha:1)
            view.nativeBackgroundColor = .init(srgbRed:0.07,green:0.08,blue:0.10,alpha:1)
            if style == nil { view.changeScrollback(10_000) }
            view.getTerminal().registerOscHandler(code:133) { [weak link] bytes in
                link?.observePrompt(String(decoding:bytes,as:UTF8.self))
            }
            runtime?.view = view
        }
        link.view = view
        view.terminalDelegate = link
        link.finder.shell = view
        configure(view)
        return view
    }

    public func makeNSView(context: Context) -> Mount {
        let view = prepareView()
        return Mount(view)
    }
    public func updateNSView(_ mount:Mount,context:Context) {
        configure(mount.shell)
        mount.cover?.layer?.backgroundColor = mount.shell.nativeBackgroundColor.cgColor
    }
    private func configure(_ view:ShellView) {
        view.attached = attached
        view.wantsFocus = wantsFocus
        view.focused = focused
        view.paneAction = paneAction
        view.paneMenu = paneMenu
        view.zoom = zoom
        view.closePane = close
        if let style, style != view.paneStyle {
            if style.profile.scrollback != view.paneStyle?.profile.scrollback { link.updateScrollback(style.profile.scrollback) }
            let previous = view.paneStyle
            view.paneStyle = style
            style.apply(to:view,previous:previous)
            view.invalidateFrame()
        } else if style == nil && view.font.pointSize != CGFloat(points) {
            view.font = .monospacedSystemFont(ofSize:CGFloat(points),weight:.regular)
        }
    }
}
