import TerminalKit
import XCTest

final class WorkspaceTests: XCTestCase {
    func testPreviewIdentityIncludesGridAndResolvedAppearance() {
        let style = PaneStyle(profile: TerminalProfile(), palette: .midnight)
        func key(_ style: PaneStyle, columns: Int = 80, rows: Int = 24, drawing: String = "idle") -> PanePreviewKey {
            PanePreviewKey(frame: TerminalFrame(columns: columns, rows: rows, drawing: drawing), style: style)
        }
        let initial = key(style)
        XCTAssertEqual(initial, key(style))
        XCTAssertNotEqual(initial, key(style, columns: 90))
        XCTAssertNotEqual(initial, key(style, rows: 30))
        XCTAssertNotEqual(initial, key(style, drawing: "next"))
        var edited = style
        edited.palette.ansi[1] = 0x112233
        XCTAssertNotEqual(initial, key(edited))
        edited = style
        edited.profile.points += 1
        XCTAssertNotEqual(initial, key(edited))
        edited = style
        edited.profile.id = UUID()
        XCTAssertNotEqual(initial, key(edited))
    }

    @MainActor func testSeparatePanesAndProviderChange() async throws {
        let a = PaneRuntime(), b = PaneRuntime()
        a.link.agent.request = "Explain"
        a.link.agent.modelID = "fixture"
        a.link.agent.provider = "Claude"
        XCTAssertEqual(a.link.agent.modelID, "")
        XCTAssertEqual(b.link.agent.provider, "Codex")
        XCTAssertNotEqual(a.link.lease, b.link.lease)
        XCTAssertEqual(TerminalTool.allCases.count, 8)
        XCTAssertThrowsError(try TerminalOperation.parse(["name":"terminal_status", "arguments":["pane":"other"]]))
        XCTAssertNil(TerminalOperation(action:.execute, value:"ls\nexit").input)
        XCTAssertThrowsError(try b.link.sendAgent(Data("whoami".utf8), id:UUID(), lease:a.link.lease, cursor:nil, command:true))
    }
}
