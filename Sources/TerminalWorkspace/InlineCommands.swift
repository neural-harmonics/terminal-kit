import SwiftUI
import TerminalCore
import TerminalUI

extension View {
    /// Keep the live terminal and prompt mounted. Only overlay completed
    /// results while the shell is accepting input on its primary screen.
    @MainActor public func inlineCommandHistory(link: ShellConnection, style: PaneStyle, enabled: Bool,
        cacheLargeResults: Bool = false, focus: @escaping () -> Void) -> some View {
        modifier(InlineCommands(transcript: link.commandHistory, link: link, finder: link.finder,
            style: style, enabled: enabled, cacheLargeResults: cacheLargeResults, focus: focus))
    }
}

private struct InlineCommands: ViewModifier {
    @ObservedObject var transcript: CommandTranscript
    @ObservedObject var link: ShellConnection
    @ObservedObject var finder: TerminalFind
    let style: PaneStyle
    let enabled: Bool
    let cacheLargeResults: Bool
    let focus: () -> Void
    @State private var promptHeight: CGFloat = 0
    @State private var offset: CGFloat = 0

    private var visible: Bool {
        enabled && !transcript.blocks.isEmpty && !link.alternate && !finder.visible
            && (link.readiness == .ready || link.readiness == .editing)
    }

    func body(content: Content) -> some View {
        GeometryReader { bounds in
            let height = bounds.size.height
            let show = visible && promptHeight > 0 && height - promptHeight > 45
            content
                .frame(width: bounds.size.width, height: height)
                .offset(y: show ? offset : 0)
                .overlay(alignment: .top) {
                    if show {
                        HistorySurface(history: transcript, link: link, style: style, revision: transcript.revision, focus: focus)
                            .frame(height: height - promptHeight)
                            .overlay(alignment: .bottom) { Divider() }
                    }
                }
                .clipped()
                .onChange(of: enabled, initial: true) { _, _ in configure() }
                .onChange(of: style.profile.scrollback) { _, _ in configure() }
                .onChange(of: cacheLargeResults) { _, _ in configure() }
                .onChange(of: visible, initial: true) { _, _ in updatePrompt() }
                .onChange(of: link.readiness) { _, _ in updatePrompt() }
                .onChange(of: transcript.promptRow) { _, _ in updatePrompt() }
                .onChange(of: bounds.size) { _, _ in DispatchQueue.main.async { updatePrompt() } }
                .onReceive(NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification)) { event in
                    guard visible, let changed = event.object as? NSView, let shell = link.view,
                        changed === shell || changed.superview === shell else { return }
                    // SwiftTerm posts frame changes before finishing grid reflow.
                    DispatchQueue.main.async { updatePrompt() }
                }
        }
    }

    // Keep the PTY at its real pane size. Translate only the displayed grid, so
    // resizing history and disclosing output cannot reflow a running program.
    private func updatePrompt() {
        guard visible, let shell = link.view, !shell.canScroll || shell.scrollPosition == 1 else {
            promptHeight = 0
            return
        }
        let grid = shell.getTerminal()
        let caret = grid.getCursorLocation().y
        let top = grid.buffer.totalLinesTrimmed + grid.getTopVisibleRow()
        let cell = shell.caretFrame.height
        guard cell > 0, shell.bounds.height >= cell else { return }
        let first = transcript.promptStart(top: top, caret: caret, columns: grid.cols,
            rows: grid.rows, editing: link.readiness == .editing)
        // The daemon's reported grid can lag the local view by several
        // resize events. Use the actual AppKit caret for the pixel offset.
        let space = max(0, shell.caretFrame.minY)
        let shift = max(0, space - 8)
        let reserved = min(space, 8) + CGFloat(caret - first + 1) * cell
        if offset != shift { offset = shift }
        if promptHeight != reserved { promptHeight = reserved }
    }

    private func configure() {
        link.configureCommandHistory(enabled: enabled, scrollback: style.profile.scrollback,
            cacheLargeResults: cacheLargeResults)
    }
}

/// A self-contained history surface for appearance editors. It has no
/// connection, agent, cache, command execution or clipboard access.
@MainActor public struct InlineCommandPreview: View {
    @StateObject private var history = CommandTranscript.preview()
    private let style: PaneStyle

    public init(style: PaneStyle) { self.style = style }

    public var body: some View {
        HistorySurface(history: history, link: nil, style: style, revision: history.revision, focus: {})
            .overlay(alignment: .bottom) { Divider() }
    }
}

private struct HistorySurface: NSViewRepresentable {
    let history: CommandTranscript
    let link: ShellConnection?
    let style: PaneStyle
    let revision: Int
    let focus: () -> Void

    func makeNSView(context: Context) -> HistoryView { HistoryView(frame: .zero) }
    func updateNSView(_ view: HistoryView, context: Context) {
        view.update(self)
    }
    static func dismantleNSView(_ view: HistoryView, coordinator: ()) { view.detach() }
}

private struct CommandHeading: View {
    let history: CommandTranscript
    let link: ShellConnection?
    let block: CommandTranscript.Block
    let style: PaneStyle
    let open: Bool
    let pinned: Bool
    let compact: Bool
    let toggle: () -> Void
    let focus: () -> Void
    @State private var hovered = false

    private var result: ShellActivity { block.result }
    private var time: Date? { block.time }
    private var foreground: Color { Color(nsColor: ShellPalette.color(style.palette.foreground)) }
    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.caption.bold()).frame(width: 12).foregroundStyle(.secondary)
                    Image(systemName: result.code == 0 ? "checkmark.circle" : "xmark.circle")
                        .foregroundStyle(result.code == 0 ? Color.green : Color.red)
                        .accessibilityLabel(result.code.map { "Exit \($0)" } ?? "Unknown exit status")
                    Text(verbatim: result.command).lineLimit(1).truncationMode(.middle)
                        .font(Font(style.profile.font)).help(result.command)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            .help(open ? "Collapse output" : "Show output")
            if block.truncated {
                Text("Partial").foregroundStyle(.secondary).help("Use ⌘F to search terminal scrollback.")
            }
            if let code = result.code, code != 0 {
                Text("Exit \(code)").foregroundStyle(.red)
            }
            Menu("Actions", systemImage: "ellipsis") { actions }
                .menuIndicator(.hidden).labelStyle(.iconOnly)
                .frame(width: 24, height: 22)
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(hovered)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    if !open && !compact {
                        Text(block.widths.count == 1 ? "1 line" : "\(block.widths.count) lines")
                            .foregroundStyle(.secondary)
                    }
                    timing
                }.fixedSize()
                EmptyView()
            }.fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline).buttonStyle(.borderless)
        .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(foreground)
        .background {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            shape.fill(foreground.opacity(hovered ? 0.10 : (pinned ? 0.075 : 0.05)))
                .overlay(shape.strokeBorder(foreground.opacity(hovered ? 0.14 : 0.07), lineWidth: 0.75))
        }
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(Color(nsColor: ShellPalette.color(style.palette.background)))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .contextMenu { actions }
    }

    private var timing: some View {
        HStack(spacing: 12) {
            if let elapsed = result.elapsed { Text(String(format: "%.2fs", elapsed)) }
            if !compact, let time {
                Divider().frame(height: 13)
                Text(time, format: Date.VerbatimFormatStyle(
                    format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                    timeZone: .current, calendar: .current))
            }
        }.foregroundStyle(.secondary).monospacedDigit()
    }

    @ViewBuilder private var actions: some View {
        if let link {
            LiveCommandActions(link: link, agent: link.agent, block: block, focus: focus)
        } else {
            Group {
                Button("Explain", systemImage: "sparkles") {}
                Button("Copy", systemImage: "doc.on.doc") {}
                Button("Run again", systemImage: "arrow.clockwise") {}
            }.disabled(true)
        }
        Divider()
        Button("Collapse All") { history.setAll(open: false) }
        Button("Expand All") { history.setAll(open: true) }
    }
}

private struct LiveCommandActions: View {
    @ObservedObject var link: ShellConnection
    @ObservedObject var agent: TerminalAgent
    let block: CommandTranscript.Block
    let focus: () -> Void
    private var result: ShellActivity { block.result }
    private var busy: Bool { agent.running || agent.paused }
    private var canRun: Bool { link.hasControl && link.promptReady && !busy }

    var body: some View {
        Button("Explain", systemImage: "sparkles") {
            Task {
                guard let runs = await block.load() else { NSSound.beep(); return }
                var activity = result
                activity.output = runs.map(\.text).joined()
                link.explain(activity)
            }
        }.disabled(busy)
        Button("Copy", systemImage: "doc.on.doc") {
            Task {
                guard let runs = await block.load() else { NSSound.beep(); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result.command + "\n" + runs.map(\.text).joined(), forType: .string)
            }
        }
        Button("Run again", systemImage: "arrow.clockwise") {
            guard canRun, let view = link.view,
                let data = TerminalOperation(action: .execute, value: result.command).input else { return }
            focus()
            link.send(source: view, data: Array(data)[...])
        }.disabled(!canRun)
    }
}

/// One flipped document, with headers and text views mounted only where the
/// clip view intersects their rows. Neither disclosure nor caching changes
/// the terminal grid's dimensions.
private final class HistoryView: NSView {
    private final class Document: NSView {
        override var isFlipped: Bool { true }
        var focus: (() -> Void)?
        override func mouseDown(with event: NSEvent) { focus?() }
    }

    private struct Row {
        let block: CommandTranscript.Block
        var top: CGFloat
        var height: CGFloat
        var bottom: CGFloat { top + height }
    }

    private let scroll = NSScrollView()
    private let document = Document()
    private let jump = NSButton(title: "↓ Latest", target: nil, action: nil)
    private var source: HistorySurface?
    private var rows = [Row]()
    private var headings = [UUID: NSHostingView<CommandHeading>]()
    private var outputs = [UUID: CommandOutput]()
    private let outputTop: CGFloat = 5
    private let outputBottom: CGFloat = 6
    private var headingHeight: CGFloat = 30
    private var lineHeight: CGFloat = 17
    private var measured = [UUID: CGFloat]()
    private var columns = 0
    private var rebuilding = false
    private var eventMonitor: Any?
    private weak var nativeScroller: NSScroller?
    private var scrollTarget: UUID?
    private var previousSize = CGSize.zero
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        scroll.identifier = .init("command-history")
        addSubview(scroll)
        jump.target = self
        jump.action = #selector(latest)
        jump.bezelStyle = .rounded
        jump.controlSize = .small
        jump.isHidden = true
        jump.identifier = .init("history-latest")
        jump.toolTip = "Jump to the latest command"
        addSubview(jump)
        // AppKit can switch from overlay to legacy scrollers after mounting.
        // The clip width then changes without resizing the history surface.
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipResized),
            name: NSView.frameDidChangeNotification, object: scroll.contentView)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ value: HistorySurface) {
        let changed = source?.history !== value.history || source?.revision != value.revision || source?.style != value.style
        if source?.history !== value.history || source?.style != value.style {
            measured.removeAll()
            discardViews()
        }
        source = value
        document.focus = value.focus
        if let shell = value.link?.view {
            let bar = shell.subviews.compactMap { $0 as? NSScroller }.first
            if nativeScroller !== bar {
                nativeScroller?.alphaValue = 1
                nativeScroller = bar
            }
            bar?.alphaValue = 0
            if eventMonitor == nil {
                let events: NSEvent.EventTypeMask = [.scrollWheel, .cursorUpdate, .mouseMoved, .mouseEntered, .mouseExited]
                eventMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                    guard let self, let window, event.window === window, let shell = source?.link?.view,
                        shell.window === window, !isHiddenOrHasHiddenAncestor else { return event }
                    if event.type != .scrollWheel {
                        guard pointerOverHeading else { return event }
                        if event.type == .cursorUpdate {
                            NSCursor.arrow.set()
                            return nil
                        }
                        // The text beneath a sticky heading can set its I-beam
                        // during mouse dispatch. Recheck after it finishes.
                        DispatchQueue.main.async { [weak self] in
                            if self?.pointerOverHeading == true { NSCursor.arrow.set() }
                        }
                        return event
                    }
                    // Wheel gestures over the editable prompt belong to history too.
                    guard let hit = window.contentView?.hitTest(event.locationInWindow),
                        hit === shell || hit.isDescendant(of: shell) else { return event }
                    scroll.scrollWheel(with: event)
                    return nil
                }
            }
        }
        if changed { rebuild() }
    }

    private var pointerOverHeading: Bool {
        guard let window, window.isKeyWindow else { return false }
        let point = window.mouseLocationOutsideOfEventStream
        guard bounds.contains(convert(point, from: nil)),
            let hit = window.contentView?.hitTest(point) else { return false }
        return headings.values.contains { hit === $0 || hit.isDescendant(of: $0) }
    }

    func detach() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        nativeScroller?.alphaValue = 1
        nativeScroller = nil
        source = nil
        document.focus = nil
        discardViews()
    }

    private func discardViews() {
        for view in headings.values { view.removeFromSuperview() }
        for view in outputs.values { view.removeFromSuperview() }
        headings.removeAll()
        outputs.removeAll()
    }

    @objc private func clipResized() {
        if !rebuilding && document.frame.width != scroll.contentSize.width { needsLayout = true }
    }

    override func layout() {
        super.layout()
        if previousSize != bounds.size || document.frame.width != scroll.contentSize.width { rebuild() }
    }

    private func rebuild() {
        guard let source, !rebuilding, bounds.width > 0, bounds.height > 0 else { return }
        rebuilding = true
        previousSize = bounds.size
        let history = source.history
        let anchor = history.reading
        scroll.frame = bounds
        scroll.tile()
        scroll.backgroundColor = ShellPalette.color(source.style.palette.background)
        jump.frame = CGRect(x: max(0, bounds.width - 110), y: max(0, bounds.height - 38), width: 88, height: 25)
        let font = source.style.profile.font
        lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
        headingHeight = max(30, lineHeight + 10)
        scroll.verticalLineScroll = lineHeight
        let width = scroll.contentSize.width
        let advance = max(1, ("0" as NSString).size(withAttributes: [.font: font]).width)
        let count = max(1, Int((width - 42) / advance))
        if columns != count {
            measured.removeAll()
            columns = count
        }
        var y: CGFloat = 0
        if let tail = history.blocks.last, let previous = rows.last?.block,
           tail.id == previous.id, tail !== previous {
            measured[tail.id] = nil
            outputs.removeValue(forKey: tail.id)?.removeFromSuperview()
        }
        rows.removeAll(keepingCapacity: true)
        for block in history.blocks {
            var height = headingHeight
            if block.open && !block.widths.isEmpty {
                let output = measured[block.id] ?? CGFloat(block.widths.reduce(0) {
                    $0 + max(1, ($1 + count - 1) / count)
                }) * lineHeight
                measured[block.id] = output
                height += output + outputTop + outputBottom
            }
            rows.append(Row(block: block, top: y, height: height))
            y += height
        }
        if measured.count > rows.count + 32 {
            let retained = Set(rows.map { $0.block.id })
            measured = measured.filter { retained.contains($0.key) }
        }
        let extent = max(0, y - bounds.height)
        if y < bounds.height {
            for index in rows.indices { rows[index].top += bounds.height - y }
        }
        document.frame = CGRect(x: 0, y: 0, width: width, height: max(y, bounds.height))
        let destination: CGFloat
        if let scrollTarget, let row = rows.first(where: { $0.block.id == scrollTarget }) {
            destination = row.height > bounds.height ? row.bottom - bounds.height : row.top
        } else if let anchor {
            if let row = rows.first(where: { $0.block.id == anchor.id }) {
                destination = row.top + min(row.height - 1, anchor.offset)
            } else {
                destination = 0
            }
        } else {
            destination = extent
        }
        scrollTarget = nil
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(extent, max(0, destination))))
        scroll.reflectScrolledClipView(scroll.contentView)
        rebuilding = false
        render(refresh: true)
    }

    @objc private func latest() {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.frame.height - scroll.contentSize.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
        render(refresh: false)
        source?.focus()
    }

    @objc private func scrolled() {
        guard !rebuilding, previousSize == bounds.size else { return }
        scroll.reflectScrolledClipView(scroll.contentView)
        render(refresh: false)
    }

    // Only fully hidden rows above the viewport shrink. Subtract that same
    // distance from the scroll origin to keep every visible pixel in place.
    private func compactRows(from first: Int, before visible: Int) {
        var removed: CGFloat = 0
        for i in first..<visible {
            rows[i].top -= removed
            removed += rows[i].height - headingHeight
            rows[i].height = headingHeight
        }
        guard removed > 0 else { return }
        for i in visible..<rows.count { rows[i].top -= removed }
        rebuilding = true
        defer { rebuilding = false }
        let origin = scroll.contentView.bounds.origin
        document.setFrameSize(CGSize(width: document.frame.width, height: document.frame.height - removed))
        scroll.contentView.scroll(to: CGPoint(x: origin.x, y: origin.y - removed))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func render(refresh: Bool) {
        guard let source, !rows.isEmpty else { return }
        var rect = scroll.contentView.bounds
        let history = source.history
        var low = 0
        var high = rows.count
        while low < high {
            let middle = (low + high) / 2
            if rows[middle].bottom <= rect.minY { low = middle + 1 } else { high = middle }
        }
        guard low < rows.count else { return }
        if let first = history.foldAbove(low, firstVisible: rows[low].block) {
            compactRows(from: first, before: low)
            rect = scroll.contentView.bounds
        }
        let following = rect.maxY >= document.frame.height - 1
        history.reading = following ? nil : (rows[low].block.id, rect.minY - rows[low].top)
        jump.isHidden = following
        var visible = Set<UUID>()
        for row in rows[low...] {
            if row.top >= rect.maxY { break }
            let block = row.block
            let id = block.id
            visible.insert(id)
            let headerFrame = CGRect(x: 0, y: min(max(row.top, rect.minY), row.bottom - headingHeight),
                width: rect.width, height: headingHeight)
            let showText = row.height > headingHeight && row.top + headingHeight < rect.maxY
            if showText {
                let frame = CGRect(x: 30, y: row.top + headingHeight + outputTop, width: max(1, rect.width - 42),
                    height: row.height - headingHeight - outputTop - outputBottom)
                if outputs[id] == nil {
                    let output = CommandOutput(block: block, style: source.style, frame: frame, lineHeight: lineHeight)
                    output.isSelectable = source.link != nil
                    document.addSubview(output, positioned: .below, relativeTo: nil)
                    outputs[id] = output
                }
                outputs[id]?.show(frame: frame, viewport: rect, columns: columns)
            } else {
                outputs.removeValue(forKey: id)?.removeFromSuperview()
            }
            let pinned = row.top < rect.minY && row.height > headingHeight
            if refresh || headings[id]?.rootView.pinned != pinned {
                let heading = CommandHeading(history: history, link: source.link, block: block,
                    style: source.style, open: block.open, pinned: pinned,
                    compact: headerFrame.width < 360, toggle: { [weak self] in
                        if !block.open { self?.scrollTarget = id }
                        history.toggle(block)
                        self?.source?.focus()
                    }, focus: source.focus)
                if let existing = headings[id] {
                    existing.rootView = heading
                } else {
                    let host = NSHostingView(rootView: heading)
                    host.sizingOptions = []
                    host.identifier = .init("block-toggle-" + id.uuidString)
                    host.frame = headerFrame
                    document.addSubview(host)
                    headings[id] = host
                }
            }
            if headings[id]?.frame != headerFrame { headings[id]?.frame = headerFrame }
        }
        for id in headings.keys where !visible.contains(id) {
            headings.removeValue(forKey: id)?.removeFromSuperview()
            outputs.removeValue(forKey: id)?.removeFromSuperview()
        }
    }
}
