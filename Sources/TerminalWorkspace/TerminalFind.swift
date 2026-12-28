import SwiftUI
import SwiftTerm

/// One query per emulator. AppKit's shared field editor and Find pasteboard
/// cannot identify which pane owns the search.
@MainActor public final class TerminalFind: ObservableObject {
    public weak var shell: ShellView?
    public weak var field: Field?
    @Published public private(set) var visible = false
    @Published public private(set) var atBottom = false
    @Published public private(set) var missing = false
    @Published public var options = SearchOptions() {
        didSet { if options != oldValue { restart() } }
    }
    public private(set) var query = ""
    private var lastMatch: (start:Position,end:Position,line:BufferLine,generation:UInt64,columns:Int)?

    public func open(useSelection: Bool = false) {
        guard let shell else { return }
        shell.focused()
        if useSelection || (!visible && query.isEmpty), let selected = shell.getSelection(), !selected.isEmpty {
            query = selected
            field?.stringValue = selected
            restart()
        }
        visible = true
        field?.takeFocus()
    }

    public func close() {
        guard visible else { return }
        if let shell { shell.window?.makeFirstResponder(shell) }
        visible = false
    }

    public func update(_ text:String) {
        guard query != text else { return }
        query = text
        restart()
    }

    private func restart() {
        lastMatch = nil
        shell?.clearSearch()
        navigate(previous:false)
    }

    public func navigate(previous:Bool) {
        guard let shell else { return }
        guard !query.isEmpty else {
            missing = false
            atBottom = false
            return
        }
        let grid = shell.getTerminal()
        // A click to return focus to the shell clears SwiftTerm's highlight.
        // Resume from that match only while its buffer coordinates are valid.
        if visible, !shell.selection.active, let match = lastMatch,
           grid.cols == match.columns, grid.bufferLine(atRow:match.start.row) === match.line,
           match.line.generation == match.generation {
            shell.selection.setSelection(start:match.start,end:match.end)
        }
        lastMatch = nil
        // SwiftTerm starts at the selection boundary. A reverse search from
        // the only match on the last row needs an explicit wrap.
        let selected = shell.selection.active
        var found = previous ? shell.findPrevious(query,options:options,scrollToResult:false)
                             : shell.findNext(query,options:options,scrollToResult:false)
        if !found && previous && selected {
            found = shell.findPrevious(query,options:options,scrollToResult:false)
        }
        missing = !found
        if found {
            let row = shell.selection.start.row
            if let line = grid.bufferLine(atRow:row) {
                lastMatch = (shell.selection.start,shell.selection.end,line,line.generation,grid.cols)
            }
            if shell.canScroll { shell.scrollTo(row:row - grid.rows / 2) }
            // Keep the highlight clear of the floating bar even at row zero.
            atBottom = row - grid.getTopVisibleRow() < grid.rows / 2
        }
        shell.invalidateFrame()
    }

    public final class Field: NSSearchField, NSSearchFieldDelegate {
        public weak var owner: TerminalFind?

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, owner?.visible == true, owner?.shell?.wantsFocus == true else { return }
                takeFocus()
            }
        }
        public func takeFocus() {
            guard let window, owner?.shell?.window === window else { return }
            window.makeFirstResponder(self)
            selectText(nil)
        }
        public func controlTextDidBeginEditing(_ obj:Notification) { owner?.shell?.focused() }
        public func controlTextDidChange(_ obj:Notification) {
            if (currentEditor() as? NSTextView)?.hasMarkedText() != true { owner?.update(stringValue) }
        }
    }
}

private struct TerminalQuery: NSViewRepresentable {
    let find: TerminalFind
    func makeNSView(context:Context) -> TerminalFind.Field {
        let field = TerminalFind.Field()
        field.placeholderString = "Find"
        field.owner = find
        field.delegate = field
        field.stringValue = find.query
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        find.field = field
        return field
    }
    func updateNSView(_ field:TerminalFind.Field,context:Context) {}
}

public struct TerminalFindBar: View {
    @ObservedObject var find: TerminalFind
    let background: SwiftUI.Color
    let border: SwiftUI.Color

    public init(find: TerminalFind, background: SwiftUI.Color = SwiftUI.Color(nsColor: .windowBackgroundColor),
                border: SwiftUI.Color = .secondary) {
        self.find = find
        self.background = background
        self.border = border
    }
    public var body: some View {
        if find.visible {
            HStack(spacing:7) {
                TerminalQuery(find:find).frame(minWidth:48,maxWidth:.infinity)
                if find.missing { Text("No matches").font(.caption).foregroundStyle(.secondary) }
                Menu {
                    Toggle("Match Case",isOn:$find.options.caseSensitive)
                    Toggle("Whole Words",isOn:$find.options.wholeWord)
                    Toggle("Regular Expression",isOn:$find.options.regex)
                } label: {
                    Image(systemName:find.options == SearchOptions() ? "slider.horizontal.3" : "checkmark.circle.fill")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Find options")
                    .help("Find options")
                Button("Previous match",systemImage:"chevron.up") { find.navigate(previous:true) }
                    .help("Previous match")
                Button("Next match",systemImage:"chevron.down") { find.navigate(previous:false) }
                    .help("Next match")
                Button("Close find",systemImage:"xmark",action:find.close)
                    .help("Close Find (Esc)")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small)
            .padding(7).frame(maxWidth:420)
            .background(background,in:RoundedRectangle(cornerRadius:9))
            .overlay { RoundedRectangle(cornerRadius:9).strokeBorder(border) }
            .padding(6).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:find.atBottom ? .bottomTrailing : .topTrailing)
        }
    }
}
