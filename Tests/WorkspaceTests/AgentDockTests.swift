import TerminalKit
@testable import TerminalWorkspace
import XCTest

final class AgentDockTests: XCTestCase {
    func testLegacyPaneAndIndependentDockPreferences() throws {
        let id = UUID(), second = UUID()
        let data = Data(#"{"terminal":"\#(id)","zoom":2}"#.utf8)
        var pane = try JSONDecoder().decode(TerminalPaneState.self, from: data)
        XCTAssertNil(pane.agentLayout)
        XCTAssertEqual(TerminalAgentLayout().placement, .bottom)
        var layout = TerminalLayout(tree: .pane(id), focus: id)
        layout.insert(second, beside: id, vertical: true)
        pane.agentLayout = TerminalAgentLayout(placement: .left, width: 435, height: 247)
        layout.set(pane, for: id)
        let restored = try JSONDecoder().decode(TerminalLayout.self, from: JSONEncoder().encode(layout))
        XCTAssertEqual(restored.state(id), pane)
        XCTAssertNil(restored.state(second).agentLayout)
    }

    func testNarrowPaneUsesBottomWithoutReplacingSidePreference() {
        for side in [TerminalAgentPlacement.left, .right] {
            let saved = TerminalAgentLayout(placement: side, width: 420, height: 290)
            func geometry(_ width: CGFloat, _ height: CGFloat = 600) -> AgentDockGeometry {
                AgentDockGeometry(saved, in: CGSize(width: width, height: height))
            }
            XCTAssertEqual(geometry(659).placement, .bottom)
            XCTAssertEqual(geometry(659).extent, 290)
            XCTAssertEqual(geometry(659, 200).extent, 135)
            XCTAssertEqual(geometry(0, 0).extent, 0)
            XCTAssertEqual(geometry(660).placement, side)
            XCTAssertEqual(geometry(660).extent, 300)
            XCTAssertEqual(geometry(900).extent, 420)
        }
    }
}
