import TerminalRuntime
import XCTest

final class RecordTests: XCTestCase {
    func testRecordCannotRedirectIdentity() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = TerminalRecord(id: UUID(), title: "Shell", folder: folder.path, executable: "/bin/bash")
        let wrongID = UUID()
        try JSONEncoder().encode(record).write(to: folder.appendingPathComponent(wrongID.uuidString))
        XCTAssertNil(TerminalRecord.read(id: wrongID, directory: folder))
        try JSONEncoder().encode(record).write(to: folder.appendingPathComponent(record.id.uuidString))
        XCTAssertEqual(TerminalRecord.read(id: record.id, directory: folder), record)
    }
}
