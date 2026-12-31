import TerminalKit
@testable import TerminalWorkspace
import XCTest

final class CommandHistoryTests: XCTestCase {
    @MainActor func testSampleUsesIndependentStyledBlocksWithoutCaching() async throws {
        let sample = CommandTranscript.preview()
        let other = CommandTranscript.preview()
        XCTAssertEqual(sample.blocks.map(\.result.code), [0, 1, 0, 0])
        XCTAssertTrue(sample.blocks.allSatisfy { $0.time != nil && $0.open && !$0.cached })
        XCTAssertTrue(sample.blocks[1].memory?.contains { $0.foreground == .ansi(1) } == true)
        for block in sample.blocks {
            let text = try XCTUnwrap(block.memory).map(\.text).joined()
            XCTAssertEqual(text.split(separator: "\n").map(\.count), block.widths)
        }
        sample.toggle(sample.blocks[0])
        XCTAssertFalse(sample.blocks[0].open)
        XCTAssertTrue(other.blocks[0].open)
    }

    func testPromptRedrawsDoNotAccumulateRowsDuringResize() {
        var prompt = CommandTranscript.PromptAnchor(row: 54, columns: 110, rows: 31)
        XCTAssertEqual(prompt.start(top: 25, caret: 30, columns: 110, rows: 31, editing: false), 29)
        for (columns, rows) in [(70, 18), (100, 18), (100, 40), (110, 31)] {
            for top in 90...105 {
                XCTAssertEqual(prompt.start(top: top, caret: rows - 1, columns: columns, rows: rows,
                    editing: false), rows - 2)
            }
        }
        // A real wrapped input line extends the prompt, then clearing it restores the two rows.
        XCTAssertEqual(prompt.start(top: 106, caret: 30, columns: 110, rows: 31, editing: true), 28)
        XCTAssertEqual(prompt.start(top: 105, caret: 30, columns: 110, rows: 31, editing: false), 29)
    }

    private func result(_ text: String) -> ShellActivity {
        ShellActivity(id: UUID(), command: "test", output: text, code: 0)
    }

    @MainActor func testLineBudgetIgnoresDisclosureAndKeepsCompleteCommands() async throws {
        let history = CommandTranscript()
        history.lineLimit = 40
        for id in 1...40 { history.append(result(String(id))) }
        XCTAssertEqual(history.blocks.count, 40)
        history.setAll(open: false)
        history.append(result("a\nb\nc"))
        XCTAssertEqual(history.blocks.count, 38)
        let first = try XCTUnwrap(history.blocks.first)
        XCTAssertEqual(first.memory?.first?.text, "4")
        history.setAll(open: true)
        history.lineLimit = 4
        XCTAssertEqual(history.blocks.count, 2)
        history.append(result("a\nb\nc\nd\ne"))
        XCTAssertEqual(history.blocks.count, 1)
        let tail = try XCTUnwrap(history.blocks.last)
        XCTAssertTrue(tail.truncated)
        XCTAssertEqual(tail.memory?.first?.text, "b\nc\nd\ne")
        history.lineLimit = 2
        XCTAssertEqual(history.blocks.last?.memory?.first?.text, "d\ne")
        XCTAssertEqual(history.blocks.last?.id, tail.id)
        XCTAssertTrue(history.blocks.last?.open == true)
    }

    @MainActor func testManualDisclosureAndReplay() async throws {
        let history = CommandTranscript()
        history.enabled = true
        let first = result("a")
        history.receive(first, replay: true)
        history.receive(first, replay: true)
        XCTAssertEqual(history.blocks.count, 1)
        let block = try XCTUnwrap(history.blocks.first)
        XCTAssertEqual(block.memory?.first?.foreground, .normal)
        XCTAssertEqual(block.memory?.first?.background, .normal)
        XCTAssertTrue(block.open)
        history.toggle(block)
        XCTAssertFalse(block.open)
        history.toggle(block)
        history.append(result("b"))
        history.append(result("c"))
        XCTAssertEqual(history.blocks.map(\.open), [true, true, true])
        XCTAssertEqual(history.foldAbove(1, firstVisible: history.blocks[1]), 0)
        XCTAssertEqual(history.blocks.map(\.open), [false, true, true])
        XCTAssertNil(history.foldAbove(0, firstVisible: block))
        history.toggle(block)
        XCTAssertTrue(block.open)
        XCTAssertNil(history.foldAbove(0, firstVisible: block))
        XCTAssertEqual(history.foldAbove(2, firstVisible: history.blocks[2]), 0)
        XCTAssertEqual(history.blocks.map(\.open), [false, false, true])
        history.setAll(open: false)
        XCTAssertFalse(history.blocks.contains(where: \.open))
        history.setAll(open: true)
        XCTAssertNil(history.foldAbove(2, firstVisible: history.blocks[2]))
        XCTAssertTrue(history.blocks.allSatisfy(\.open))
    }

    @MainActor func testViewportSurvivesEvictionAndIgnoresStaleRows() async throws {
        let history = CommandTranscript()
        history.lineLimit = 3
        for n in 1...3 { history.append(result(String(n))) }
        let old = history.blocks
        XCTAssertEqual(history.foldAbove(1, firstVisible: old[1]), 0)
        history.append(result("4"))
        XCTAssertNil(history.foldAbove(2, firstVisible: old[2]))
        XCTAssertTrue(history.blocks.allSatisfy(\.open))
        XCTAssertEqual(history.foldAbove(1, firstVisible: old[2]), 0)
        XCTAssertEqual(history.blocks.map(\.open), [false, true, true])
        history.clear()
        history.append(result("a"))
        history.append(result("b"))
        XCTAssertEqual(history.foldAbove(1, firstVisible: history.blocks[1]), 0)
    }

    @MainActor func testTemporaryCacheRoundTripDisableAndEviction() async throws {
        let history = CommandTranscript()
        let text = String(repeating: "hello 👋\n", count: 7500)
        history.append(result(text))
        let block = try XCTUnwrap(history.blocks.first)
        XCTAssertFalse(block.cached)
        history.setCaching(true)
        for _ in 0..<200 where !block.cached { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(block.cached)
        XCTAssertNil(block.memory)
        let contents = await block.load()
        XCTAssertEqual(contents?.first?.text, text)
        history.setCaching(false)
        for _ in 0..<200 where block.cached { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(block.cached)
        XCTAssertEqual(block.memory?.first?.text, text)
        history.setCaching(true)
        for _ in 0..<200 where !block.cached { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(block.cached)
        history.lineLimit = 3
        for _ in 0..<200 where history.blocks.last === block { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(history.blocks.last?.memory?.first?.text, "hello 👋\nhello 👋\n")
        XCTAssertFalse(block.cached)
        let tail = try XCTUnwrap(history.blocks.last)
        history.append(result(text))
        XCTAssertNil(tail.memory)
        history.clear()
        XCTAssertTrue(history.blocks.isEmpty)
    }
}
