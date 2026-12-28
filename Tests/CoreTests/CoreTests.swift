import TerminalCore
import XCTest

final class CoreTests: XCTestCase {
    func testReplayRequiresContiguousHistory() {
        var stream = TerminalStream(limit: 257)
        var cursor = stream.initialCursor
        let bytes = stream.append(.output(Data([65])))
        let resize = stream.append(.resize(columns: 100, rows: 40))
        XCTAssertFalse(cursor.accept(resize))
        XCTAssertTrue(cursor.accept(bytes))
        XCTAssertFalse(cursor.accept(bytes))
        XCTAssertEqual(stream.replay(after: stream.initialCursor), [bytes, resize])
        let tail = stream.append(.output(Data([66])))
        XCTAssertNil(stream.replay(after: stream.initialCursor))
        XCTAssertEqual(stream.replay(after: cursor), [resize, tail])
        XCTAssertNil(stream.replay(after: TerminalCursor(generation: UUID())))
    }

    func testTransferAndDisconnectInvalidateStaleInput() {
        var control = TerminalControl(sessionID: UUID())
        let first = control.claim(7)
        control.update(.ready)
        let epoch = control.epoch
        let next = control.claim(8)
        control.detach(7)
        XCTAssertFalse(control.owns(7, generation: first))
        XCTAssertTrue(control.owns(8, generation: next))
        control.update(.disconnected)
        XCTAssertNotEqual(epoch, control.epoch)
        control.detach(8)
        control.claim(8)
        XCTAssertFalse(control.owns(8, generation: next))
    }

    func testPaneProfileAndFocusRoundTrip() throws {
        let a = UUID(), b = UUID(), profile = UUID()
        var layout = TerminalLayout(tree: .pane(a), focus: a)
        layout.insert(b, beside: a, vertical: true)
        layout.set(TerminalPaneState(terminal: a, profile: profile), for: b)
        var saved = try JSONDecoder().decode(TerminalLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(saved, layout)
        XCTAssertEqual(saved.focus, b)
        XCTAssertTrue(saved.remove(b))
        XCTAssertEqual(saved.focus, a)
        XCTAssertNil(saved.state(a).profile)
    }
}
