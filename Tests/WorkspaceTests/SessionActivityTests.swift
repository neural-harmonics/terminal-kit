import TerminalKit
import XCTest

final class SessionActivityTests: XCTestCase {
    func testMetadataAndInference() throws {
        let shell = ShellActivity(
            directory: "/tmp/demo", started: Date(), command: "swift build --key secret123", output: "private")
        func state(_ mode: TerminalReadiness, direct: Bool = false, ssh: SSHConnectionState? = nil)
            -> SessionActivity
        {
            .classify(readiness: mode, activity: shell, directSSH: direct, ssh: ssh)
        }
        let running = state(.running)
        XCTAssertEqual(running.process, "swift")
        XCTAssertEqual(running.kind, .running)
        XCTAssertNil(SessionActivity.tool("token=secret123 ./launch"))
        XCTAssertNil(SessionActivity.tool("private"))
        let data = try JSONEncoder().encode(running)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains("secret123"))
        XCTAssertFalse(json.contains("private"))
        XCTAssertEqual(state(.unavailable, direct: true).kind, .ssh)
        XCTAssertEqual(state(.interactive).kind, .interactive)
        XCTAssertEqual(state(.ready, ssh: .lost).kind, .disconnected)
        let hidden = state(.authentication, direct: true)
        XCTAssertTrue(hidden.sensitive)
        XCTAssertNil(hidden.directory)
        XCTAssertNil(hidden.process)
        XCTAssertNil(hidden.started)
        XCTAssertEqual(
            SessionActivity.classify(
                readiness: .unavailable, activity: ShellActivity(), directSSH: false, ssh: nil
            ).kind, .unknown)
        XCTAssertEqual(
            SessionActivity.classify(
                readiness: .ready, activity: ShellActivity(), directSSH: false, ssh: nil, children: true
            ).kind, .jobs)
    }

    func testLabelsAndLegacyLayout() throws {
        let id = UUID()
        let data = Data("{\"terminal\":\"\(id)\",\"zoom\":0}".utf8)
        var old = try JSONDecoder().decode(TerminalPaneState.self, from: data)
        XCTAssertNil(old.displayName)
        old.displayName = "Tests"
        XCTAssertEqual(try JSONDecoder().decode(TerminalPaneState.self, from: JSONEncoder().encode(old)), old)
        let fail = SessionActivity.classify(
            readiness: .ready, activity: ShellActivity(command: "swift test", elapsed: 5, code: 65),
            directSSH: false, ssh: nil)
        let panes = [
            SessionPane(id: UUID(), name: nil, context: "Build", activity: SessionActivity(.running)),
            SessionPane(id: id, name: old.displayName, context: "", activity: fail),
        ]
        XCTAssertEqual(panes.priorityPane?.name, "Tests")
        XCTAssertEqual(panes.activitySummary, "1 failed · 1 running")
        XCTAssertTrue(SessionFilter.attention.includes(panes, background: false))
        XCTAssertFalse(SessionFilter.background.includes(panes, background: false))
        XCTAssertTrue(SessionFilter.running.includes(panes, background: true))
    }

    @MainActor func testNoTimeoutOnSilenceAndOneReminderPerPrompt() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SessionCloseChoice.preferred(defaults), .ask)
        defaults.set(SessionCloseChoice.keep.rawValue, forKey: SessionCloseChoice.key)
        XCTAssertEqual(SessionCloseChoice.preferred(defaults), .keep)
        defaults.set(true, forKey: SessionCloseChoice.notify)
        var sent = [UUID]()
        let feed = SessionActivityFeed(
            defaults: defaults,
            delay: { minutes in
                XCTAssertEqual(minutes, 5)
                try await Task.sleep(for: .milliseconds(10))
            }, notify: { id, _ in sent.append(id) })
        let a = UUID()
        let b = UUID()
        feed.setHidden([a, b])
        feed.receive(a, SessionActivity(.running))
        feed.receive(b, SessionActivity(.possibleSignIn))
        feed.receive(b, SessionActivity(.possibleSignIn))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(sent, [b])
        XCTAssertEqual(feed.background, [a, b])
        XCTAssertEqual(feed.attention, [b])
        feed.acknowledge(b)
        XCTAssertTrue(feed.attention.isEmpty)
        feed.receive(b, SessionActivity(.unknown))
        feed.receive(b, SessionActivity(.possibleSignIn))
        feed.setHidden([a])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(sent, [b])
        XCTAssertEqual(feed.values[a]?.kind, .running)
        feed.setNeedsInput(true, for: a)
        XCTAssertEqual(feed.activity(for: a)?.kind, .input)
        XCTAssertEqual(feed.attention, [a])
        XCTAssertEqual(sent, [b, a])
        feed.receive(a, SessionActivity(.possibleSignIn))
        XCTAssertTrue(feed.activity(for: a)?.sensitive == true)
        feed.acknowledge(a)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(sent, [b, a])
        feed.receive(a, SessionActivity(.running))
        feed.setNeedsInput(false, for: a)
        XCTAssertEqual(feed.activity(for: a)?.kind, .running)
        feed.forget(a)
        XCTAssertTrue(feed.background.isEmpty)
    }
}
