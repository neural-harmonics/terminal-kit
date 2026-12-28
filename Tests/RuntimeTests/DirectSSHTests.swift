import TerminalRuntime
import XCTest

final class DirectSSHTests: XCTestCase {
    func testDefaultLoginHasNoRemoteCommand() throws {
        let login = DirectSSH(destination: "me@build-box")
        XCTAssertEqual(try login.arguments(command: nil), ["/usr/bin/ssh", "-tt", "--", "me@build-box"])
        for invalid in ["", "-oProxyCommand=x", "user@-v", "a\nb", "a b", "a@", "a@b@c", "host;id"] {
            XCTAssertThrowsError(try DirectSSH(destination: invalid).arguments(command:nil))
        }
    }

    func testDirectoryAndExplicitCommandAreLiteralArguments() throws {
        let login = DirectSSH(destination: "build", directory: "/tmp/Dev's Work", shell:"/bin/sh")
        let args = try login.arguments(command: "echo 'ok'")
        XCTAssertEqual(args.last, "cd '/tmp/Dev'\\''s Work' && exec '/bin/sh' -c 'echo '\\''ok'\\'''")
        XCTAssertThrowsError(try DirectSSH(destination:"build",directory:"../tmp").arguments(command:nil))
        XCTAssertThrowsError(try login.arguments(command:"a\nb"))
    }
}
