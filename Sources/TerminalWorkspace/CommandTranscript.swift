import CryptoKit
import Foundation
import TerminalCore
import struct SwiftTerm.Attribute
import class SwiftTerm.Terminal

// Keep terminal styling independent of the current theme and font, including
// while output is in the optional temporary cache.
enum CommandInk: Codable, Equatable {
    case normal, inverted, ansi(UInt8), rgb(UInt8, UInt8, UInt8)

    init(_ color: Attribute.Color) {
        switch color {
        case .defaultColor: self = .normal
        case .defaultInvertedColor: self = .inverted
        case .trueColor(let r, let g, let b): self = .rgb(r, g, b)
        case .ansi256(let index): self = .ansi(index)
        }
    }
}

struct CommandRun: Codable {
    let foreground: CommandInk
    let background: CommandInk
    let flags: UInt8
    var text: String

    // SwiftTerm's Attribute.empty uses an inverted background. Replayed
    // plain text needs the terminal's normal foreground and background.
    init(plain text: String, foreground: CommandInk = .normal) {
        self.foreground = foreground
        background = .normal
        flags = 0
        self.text = text
    }

    init(_ attribute: Attribute, _ text: String) {
        foreground = CommandInk(attribute.fg)
        background = CommandInk(attribute.bg)
        flags = attribute.style.rawValue
        self.text = text
    }
}

// The file has no directory entry after creation. The last close (including a
// process exit) releases it, even if the app is killed during a cache write.
private final class CachedOutput {
    private let file: FileHandle
    private let key: SymmetricKey
    private let count: Int

    init(_ runs: [CommandRun], key: SymmetricKey) throws {
        let clear = try PropertyListEncoder().encode(runs)
        guard let sealed = try AES.GCM.seal(clear, using: key).combined else { throw CocoaError(.fileWriteUnknown) }
        var template = FileManager.default.temporaryDirectory.appendingPathComponent("terminal-history-XXXXXX").path.utf8CString
        let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard template.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { throw CocoaError(.fileWriteUnknown) }
        self.key = key
        count = sealed.count
        try file.write(contentsOf: sealed)
    }

    func read() throws -> [CommandRun] {
        // Positional reads let a copy and a display request overlap safely.
        var data = Data(count: count)
        let size = data.withUnsafeMutableBytes { pread(file.fileDescriptor, $0.baseAddress!, count, 0) }
        guard size == count else { throw CocoaError(.fileReadCorruptFile) }
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
        return try PropertyListDecoder().decode([CommandRun].self, from: clear)
    }
}

@MainActor final class CommandTranscript: ObservableObject {
    fileprivate struct Capture {
        var runs: [CommandRun] = []
        var widths: [Int] = []
        var truncated = false

        init() {}
        init(_ result: ShellActivity, limit: Int) {
            truncated = result.truncated == true
            guard !result.output.isEmpty else { return }
            let lines = result.output.split(separator: "\n", omittingEmptySubsequences: false)
            let retained = lines.suffix(limit)
            truncated = truncated || lines.count > limit
            widths = retained.map(\.count)
            runs = [CommandRun(plain: retained.joined(separator: "\n"))]
        }
    }

    @MainActor final class Block {
        let id: UUID
        let result: ShellActivity
        let time: Date?
        let widths: [Int]
        let truncated: Bool
        var open = false
        private(set) var memory: [CommandRun]?
        private var cache: CachedOutput?
        private var transfer: Task<Void, Never>?
        var cached: Bool { cache != nil }
        var lines: Int { max(1, widths.count) }

        fileprivate init(id: UUID, result: ShellActivity, capture: Capture, time: Date?) {
            self.id = id
            var metadata = result
            metadata.output = ""
            metadata.truncated = capture.truncated
            self.result = metadata
            self.time = time
            widths = capture.widths
            truncated = capture.truncated
            memory = capture.runs
        }

        fileprivate func store(using key: SymmetricKey?) {
            transfer?.cancel()
            transfer = nil
            if let key, let runs = memory, runs.reduce(0, { $0 + $1.text.utf8.count }) >= 65_536 {
                transfer = Task { [weak self] in
                    let saved = await Task.detached(priority: .utility) { try? CachedOutput(runs, key: key) }.value
                    guard !Task.isCancelled, let saved, let self else { return }
                    cache = saved
                    memory = nil
                    transfer = nil
                }
            } else if key == nil, let stored = cache {
                transfer = Task { [weak self] in
                    let restored = await Task.detached(priority: .utility) { try? stored.read() }.value
                    guard !Task.isCancelled, let self else { return }
                    memory = restored
                    cache = nil
                    transfer = nil
                }
            }
        }

        func load() async -> [CommandRun]? {
            if let memory { return memory }
            guard let cache else { return nil }
            return await Task.detached(priority: .userInitiated) { try? cache.read() }.value
        }

        fileprivate func discard() {
            transfer?.cancel()
            transfer = nil
            cache = nil
            memory = nil
        }
    }

    private struct Start {
        let row: Int
        let column: Int
        let columns: Int
        let time: Date
    }
    private var start: Start?
    private var pending: [ShellActivity] = []
    private var key: SymmetricKey?
    private var cost = 0
    // The surface is temporarily unmounted while the shell runs a command.
    // Track the first intersecting row here, across those remounts.
    private var viewportStart = 0
    private var ids = Set<UUID>()
    private(set) var blocks: [Block] = []
    @Published private(set) var revision = 0
    @Published private(set) var promptRow: Int?
    private var prompt = PromptAnchor()

    // Zsh can repaint a full-width prompt many times without a new OSC A.
    // After reflow, only actual editing can extend the measured prompt.
    struct PromptAnchor {
        private var row: Int?
        private var columns: Int
        private var rows: Int
        private var depth = 0
        private var editDepth = 0
        private var reflowed = false

        init(row: Int? = nil, columns: Int = 0, rows: Int = 0) {
            self.row = row
            self.columns = columns
            self.rows = rows
        }

        mutating func start(top: Int, caret: Int, columns: Int, rows: Int, editing: Bool) -> Int {
            let cursor = top + caret
            if columns != self.columns || rows != self.rows {
                self.columns = columns
                self.rows = rows
                reflowed = true
                row = cursor - (editing ? editDepth : depth)
            }
            if reflowed && !editing { row = cursor - depth }
            let first = max(0, min(caret, (row ?? cursor) - top))
            editDepth = caret - first
            if !reflowed && !editing { depth = editDepth }
            return first
        }
    }

    func promptStart(top: Int, caret: Int, columns: Int, rows: Int, editing: Bool) -> Int {
        prompt.start(top: top, caret: caret, columns: columns, rows: rows, editing: editing)
    }
    var enabled = false
    var lineLimit = 10_000 {
        didSet { if lineLimit != oldValue { trim(); revision &+= 1 } }
    }
    var reading: (id: UUID, offset: CGFloat)?

    func setCaching(_ enabled: Bool) {
        guard enabled != (key != nil) else { return }
        key = enabled ? SymmetricKey(size: .bits256) : nil
        for block in blocks { block.store(using: key) }
    }

    func toggle(_ block: Block) {
        block.open.toggle()
        revision &+= 1
    }

    func setAll(open: Bool) {
        // Expand All must also expose history already above the viewport.
        // Establish a new starting point on the next layout.
        if open { viewportStart = blocks.count }
        for block in blocks { block.open = open }
        revision &+= 1
    }

    /// Fold only rows that passed the top edge. Return the first changed
    /// index so the surface can compensate in the same scroll transaction.
    /// A stale layout may still be displayed while scrollback is being trimmed.
    func foldAbove(_ index: Int, firstVisible: Block) -> Int? {
        guard blocks.indices.contains(index), blocks[index] === firstVisible else { return nil }
        defer { viewportStart = index }
        guard index > viewportStart else { return nil }
        var firstChanged: Int?
        for i in viewportStart..<index where blocks[i].open {
            blocks[i].open = false
            if firstChanged == nil { firstChanged = i }
        }
        return firstChanged
    }

    private func trim() {
        var remove = 0
        while cost > lineLimit && remove + 1 < blocks.count {
            let oldest = blocks[remove]
            ids.remove(oldest.id)
            cost -= oldest.lines
            oldest.discard()
            remove += 1
        }
        if remove > 0 {
            blocks.removeFirst(remove)
            viewportStart = max(0, viewportStart - remove)
        }
        // A profile can shrink while its newest result is still on screen.
        guard cost > lineLimit, let block = blocks.last else { return }
        if let runs = block.memory {
            keepTail(of: block, runs: runs)
        } else {
            Task { [weak self] in
                guard let runs = await block.load(), let self, blocks.last === block, cost > lineLimit else { return }
                keepTail(of: block, runs: runs)
                revision &+= 1
            }
        }
    }

    private func keepTail(of block: Block, runs: [CommandRun]) {
        var capture = Capture()
        capture.truncated = true
        capture.widths = Array(block.widths.suffix(lineLimit))
        var skip = block.lines - lineLimit
        for var run in runs {
            if skip > 0 {
                var text = run.text[...]
                while skip > 0, let end = text.firstIndex(of: "\n") {
                    text = text[text.index(after: end)...]
                    skip -= 1
                }
                guard skip == 0, !text.isEmpty else { continue }
                run.text = String(text)
            }
            capture.runs.append(run)
        }
        let tail = Block(id: block.id, result: block.result, capture: capture, time: block.time)
        tail.open = block.open
        block.discard()
        blocks = [tail]
        cost = tail.lines
        if let key { tail.store(using: key) }
    }

    func clear(keepingPrompt: Bool = false) {
        for block in blocks { block.discard() }
        blocks.removeAll()
        pending.removeAll()
        ids.removeAll()
        viewportStart = 0
        reading = nil
        cost = 0
        start = nil
        if !keepingPrompt {
            promptRow = nil
            prompt = PromptAnchor()
        }
        revision &+= 1
    }

    /// Seed a standalone, memory-only sample using the same styled runs,
    /// disclosure state and layout measurements as captured commands.
    static func preview() -> CommandTranscript {
        let history = CommandTranscript()
        let start = Calendar.current.date(bySettingHour: 14, minute: 32, second: 0, of: Date())!
        func add(_ command: String, _ seconds: Int, _ duration: Double, _ code: Int, _ runs: [CommandRun]) {
            var capture = Capture()
            capture.runs = runs
            capture.widths = runs.map(\.text).joined().split(separator: "\n", omittingEmptySubsequences: false).map(\.count)
            let id = UUID()
            history.record(ShellActivity(id: id, command: command, elapsed: duration, code: code),
                capture: capture, time: start.addingTimeInterval(Double(seconds)))
        }
        add("git status", 0, 0.04, 0, [
            CommandRun(plain: "A  ", foreground: .ansi(2)), CommandRun(plain: "Tests/Theme.swift\n"),
            CommandRun(plain: " M ", foreground: .ansi(1)), CommandRun(plain: "App/Terminal.swift")
        ])
        add("swiftlint", 3, 0.86, 1, [
            CommandRun(plain: "12: "), CommandRun(plain: "error: ", foreground: .ansi(1)),
            CommandRun(plain: "Unused import")
        ])
        add("swift build", 8, 12.04, 0, [
            CommandRun(plain: "[3/3] ", foreground: .ansi(8)), CommandRun(plain: "Linking ", foreground: .ansi(6)),
            CommandRun(plain: "App\n"), CommandRun(plain: "✓ ", foreground: .ansi(2)), CommandRun(plain: "Build complete")
        ])
        add("swift test", 22, 0.42, 0, [
            CommandRun(plain: "✓ ", foreground: .ansi(2)), CommandRun(plain: "12 tests passed")
        ])
        return history
    }

    func append(_ result: ShellActivity) {
        record(result, capture: Capture(result, limit: lineLimit), time: nil)
    }

    private func record(_ result: ShellActivity, capture: Capture, time: Date?) {
        guard let id = result.id, ids.insert(id).inserted else { return }
        let block = Block(id: id, result: result, capture: capture, time: time)
        block.open = true
        blocks.append(block)
        cost += block.lines
        trim()
        if let key { block.store(using: key) }
        revision &+= 1
    }

    func receive(_ result: ShellActivity, replay: Bool) {
        guard enabled else { return }
        if replay { append(result) } else { pending.append(result) }
    }

    func observe(_ marker: String, view: ShellView, replaying: Bool) {
        let grid = view.getTerminal()
        let cursor = grid.getCursorLocation()
        let row = grid.buffer.totalLinesTrimmed + grid.getTopVisibleRow() + cursor.y
        if marker == "A" || marker == "V;A" {
            prompt = PromptAnchor(row: row, columns: grid.cols, rows: grid.rows)
            if !replaying {
                for record in pending { append(record) }
                pending.removeAll()
            }
            promptRow = row
        } else if marker == "C" || marker.hasPrefix("V;C;") {
            promptRow = nil
            start = Start(row: row, column: cursor.x, columns: grid.cols, time: Date())
        } else if marker.hasPrefix("D;") || marker.hasPrefix("V;D;") {
            defer { start = nil }
            guard !replaying, !pending.isEmpty else { return }
            let result = pending.removeFirst()
            guard enabled, let start, view.scrollPosition == 1 || !view.canScroll,
                  start.columns == grid.cols, row >= start.row else {
                append(result)
                return
            }
            record(result, capture: capture(grid, from: start, to: row, column: cursor.x), time: start.time)
        }
    }

    private func capture(_ grid: Terminal, from start: Start, to end: Int, column: Int) -> Capture {
        let first = max(start.row, grid.buffer.totalLinesTrimmed)
        var result = Capture()
        result.truncated = first > start.row
        var width = 0
        var cells = 0
        var newline = false
        for row in stride(from: end, through: first, by: -1) {
            if row == end && column == 0 { continue }
            guard result.widths.count < lineLimit, let line = grid.getScrollInvariantLine(row: row) else {
                result.truncated = true
                break
            }
            var runs: [CommandRun] = []
            var last: Attribute?
            var col = row == start.row ? start.column : 0
            let limit = min(line.count, line.getTrimmedLength(), row == end ? column : grid.cols)
            let length = max(0, limit - col)
            while col < limit {
                let cell = line[col]
                if last != cell.attribute {
                    last = cell.attribute
                    runs.append(CommandRun(cell.attribute, ""))
                }
                let glyph = grid.getCharacter(for: cell)
                runs[runs.count - 1].text.append(glyph == "\0" ? " " : glyph)
                col += max(1, Int(cell.width))
            }
            if newline {
                if runs.isEmpty { runs.append(CommandRun(plain: "")) }
                runs[runs.count - 1].text.append("\n")
            }
            cells += length
            if cells > 16_777_216 || result.runs.count + runs.count > 262_144 {
                result.truncated = true
                break
            }
            result.runs.append(contentsOf: runs.reversed())
            width += length
            newline = !line.isWrapped
            if newline {
                result.widths.append(width)
                width = 0
            }
        }
        if width > 0 { result.widths.append(width) }
        result.runs.reverse()
        result.widths.reverse()
        return result
    }
}
