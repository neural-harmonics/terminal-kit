import TerminalKit
@testable import TerminalWorkspace
import XCTest

final class AgentDockTests: XCTestCase {
    @MainActor func testFirstOpenRequiresAnExplicitChoiceAndReopeningKeepsIt() {
        let link = ShellConnection()
        link.toggleAgent()
        XCTAssertTrue(link.agent.provider.isEmpty)
        XCTAssertFalse(link.agent.hasSession)
        XCTAssertEqual(link.agent.providerChoices, ["NHAgent", "Codex", "Claude"])
        link.agent.provider = "Codex"
        link.toggleAgent()
        link.toggleAgent()
        XCTAssertEqual(link.agent.provider, "Codex")
        XCTAssertTrue(link.agent.hasSession)
        XCTAssertTrue(ShellConnection().agent.provider.isEmpty)
    }

    @MainActor func testChoosingFirstAgentKeepsUnsentExplanationAndSwitchingClearsContext() {
        let link = ShellConnection()
        link.explain(nil, selection: "selected text")
        link.agent.run(link, path: "/unused")
        XCTAssertFalse(link.agent.running)
        XCTAssertTrue(link.agent.entries.isEmpty)
        XCTAssertTrue(link.agent.provider.isEmpty)
        link.agent.provider = "NHAgent"
        XCTAssertEqual(link.agent.request, "Explain this selection.")
        XCTAssertEqual(link.agent.attachment?.label, "Selection · selected text")
        XCTAssertTrue(link.agent.status.isEmpty)
        link.agent.provider = "Claude"
        XCTAssertNil(link.agent.attachment)
    }

    @MainActor func testCustomRegistryKeepsItsOrderWithoutAddingAnAgent() {
        let agent = TerminalAgent(registry: ProviderRegistry(all: [ClaudeProvider(), CodexProvider()]))
        XCTAssertEqual(agent.providerChoices, ["Claude", "Codex"])
        XCTAssertTrue(agent.provider.isEmpty)
    }

    @MainActor func testExecutionHostIsPaneLocalAndNeverCarriedToAnotherProvider() {
        let agent = TerminalAgent()
        agent.provider = "NHAgent"
        agent.modelID = "local"
        agent.request = "draft"
        agent.selectExecutionHost("ssh", reply: nil)
        XCTAssertNil(agent.executionHost)
        agent.selectExecutionHost("ssh") { _,_ in Data() }
        XCTAssertEqual(agent.executionHost, "ssh")
        XCTAssertTrue(agent.modelID.isEmpty)
        XCTAssertEqual(agent.request, "draft")
        XCTAssertNil(TerminalAgent().executionHost)
        agent.provider = "Claude"
        XCTAssertNil(agent.executionHost)
    }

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
