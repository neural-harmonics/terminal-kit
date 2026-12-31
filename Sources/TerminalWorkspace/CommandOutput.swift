import AppKit
import TerminalUI
import struct SwiftTerm.CharacterStyle

/// One selectable document for the visible result. It never owns a scroller.
final class CommandOutput: NSTextView {
    private var loading: Task<Void, Never>?
    private var content: [CommandRun] = []
    private var offsets: [Int] = []
    private var runsByLine: [Int] = []
    private var page: Range<Int>?
    private var renderer: OutputRenderer!
    private var lineHeight: CGFloat = 0
    private var fullFrame = CGRect.zero
    private var viewport = CGRect.zero
    private var columns = 0
    private var widths: [Int] = []

    convenience init(block: CommandTranscript.Block, style: PaneStyle, frame: NSRect, lineHeight: CGFloat) {
        self.init(frame: frame)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        textContainer?.containerSize = NSSize(width: frame.width, height: .greatestFiniteMagnitude)
        isVerticallyResizable = false
        self.lineHeight = lineHeight
        widths = block.widths
        identifier = .init("block-output-" + block.id.uuidString)
        renderer = OutputRenderer(style: style)
        if let runs = block.memory {
            install(runs)
        } else {
            textColor = ShellPalette.color(style.palette.foreground)
            string = "Loading output…"
            loading = Task { [weak self] in
                let runs = await block.load()
                guard !Task.isCancelled, let self else { return }
                if let runs {
                    install(runs)
                    displayPage()
                } else {
                    string = "Output unavailable. Use ⌘F to search terminal scrollback."
                }
            }
        }
    }

    private func install(_ runs: [CommandRun]) {
        content = runs
        // Live captures break runs at logical line endings. Daemon fallback
        // text is a single bounded run and doesn't need a page index.
        if widths.count > 2048 && runs.count >= widths.count {
            var starts = [0]
            for i in runs.indices where runs[i].text.hasSuffix("\n") { starts.append(i + 1) }
            if starts.count == widths.count { runsByLine = starts + [runs.count] }
        }
    }

    func show(frame: CGRect, viewport: CGRect, columns: Int) {
        self.viewport = viewport
        fullFrame = frame
        if columns != self.columns {
            self.columns = columns
            offsets = [0]
            for width in widths { offsets.append(offsets.last! + max(1, (width + columns - 1) / columns)) }
        }
        displayPage()
    }

    private func displayPage() {
        guard !content.isEmpty else {
            frame = CGRect(x: fullFrame.minX, y: max(fullFrame.minY, viewport.minY + 40),
                width: fullFrame.width, height: lineHeight * 2)
            return
        }
        guard !runsByLine.isEmpty, selectedRange().length == 0 else {
            if frame != fullFrame { frame = fullFrame }
            if page == nil { setPage(0..<widths.count, frame: fullFrame) }
            return
        }
        // Render just the visible lines and a buffer at each end. Scrolling
        // within this buffer needs no text layout or attributed string changes.
        func line(_ y: CGFloat) -> Int {
            let target = Int((y - fullFrame.minY) / lineHeight)
            var low = 0
            var high = widths.count
            while low + 1 < high {
                let mid = (low + high) / 2
                if offsets[mid] <= target { low = mid } else { high = mid }
            }
            return low
        }
        let first = line(viewport.minY)
        let last = line(viewport.maxY)
        let range: Range<Int>
        if let page, page.contains(first), page.contains(last), page.count < 1024 {
            range = page
        } else {
            range = max(0, first - 128)..<min(widths.count, last + 129)
        }
        let y = CGFloat(offsets[range.lowerBound]) * lineHeight
        let end = CGFloat(offsets[range.upperBound]) * lineHeight
        setPage(range, frame: CGRect(x: fullFrame.minX, y: fullFrame.minY + y, width: fullFrame.width, height: end - y))
    }

    private func setPage(_ range: Range<Int>, frame: CGRect) {
        if self.frame != frame { self.frame = frame }
        guard range != page else { return }
        page = range
        let runs = runsByLine.isEmpty ? content[...] : content[runsByLine[range.lowerBound]..<runsByLine[range.upperBound]]
        textStorage?.setAttributedString(renderer.render(runs, lineHeight: lineHeight))
    }

    override func mouseDown(with event: NSEvent) {
        // A drag or Select All can cross any page boundary.
        if !content.isEmpty { setPage(0..<widths.count, frame: fullFrame) }
        super.mouseDown(with: event)
    }

    deinit { loading?.cancel() }
}

@MainActor private struct OutputRenderer {
    let style: PaneStyle
    func render(_ runs: ArraySlice<CommandRun>, lineHeight: CGFloat) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        let font = style.profile.font
        for run in runs {
            let traits = CharacterStyle(rawValue: run.flags)
            var foreground = color(run.foreground, bright: traits.contains(.bold))
            var background = color(run.background, bright: false, background: true)
            if traits.contains(.inverse) { swap(&foreground, &background) }
            if traits.contains(.invisible) { foreground = background }
            var face = font
            if traits.contains(.bold) { face = NSFontManager.shared.convert(face, toHaveTrait: .boldFontMask) }
            if traits.contains(.italic) { face = NSFontManager.shared.convert(face, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [
                .paragraphStyle: paragraph, .font: face, .foregroundColor: traits.contains(.dim) ? foreground.withAlphaComponent(0.6) : foreground,
                .backgroundColor: background
            ]
            if traits.contains(.underline) { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if traits.contains(.crossedOut) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            text.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return text
    }

    private func color(_ value: CommandInk, bright: Bool = false, background: Bool = false) -> NSColor {
        let palette = style.palette
        switch value {
        case .normal: return ShellPalette.color(background ? palette.background : palette.foreground)
        case .inverted: return ShellPalette.color(background ? palette.foreground : palette.background)
        case .rgb(let r, let g, let b):
            return ShellPalette.color(Int(r) << 16 | Int(g) << 8 | Int(b))
        case .ansi(let code):
            let index = Int(code)
            if index < 16 { return ShellPalette.color(palette.ansi[bright && index < 8 ? index + 8 : index]) }
            if index >= 232 {
                return NSColor(white: CGFloat(8 + 10 * (index - 232)) / 255, alpha: 1)
            }
            let cube = index - 16
            let levels = [0, 95, 135, 175, 215, 255]
            return ShellPalette.color(levels[cube / 36] << 16 | levels[cube / 6 % 6] << 8 | levels[cube % 6])
        }
    }
}
