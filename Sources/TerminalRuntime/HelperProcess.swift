import Foundation

public enum HelperProcess {
    public static func execute(_ p: Process, _ bytes: Data?, label: String = "Helper command") throws -> String {
        let output = Pipe()
        let errors = Pipe()
        let input = Pipe()
        p.standardOutput = output
        p.standardError = errors
        p.standardInput = input
        try Task.checkCancellation()
        try p.run()
        if Task.isCancelled { p.terminate() }
        let diagnostics = DispatchQueue(label: "helper.errors")
        let data = NSMutableData()
        diagnostics.async { data.append(errors.fileHandleForReading.readDataToEndOfFile()) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) { if p.isRunning { p.terminate() } }
        if let bytes { try? input.fileHandleForWriting.write(contentsOf: bytes) }
        try? input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let detail = diagnostics.sync { String(decoding: (data as Data).prefix(1024), as: UTF8.self) }
        guard p.terminationStatus == 0 else {
          throw RemoteFailure(
            detail.isEmpty ? "\(label) exited with status \(p.terminationStatus)." : detail)
        }
        return String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
