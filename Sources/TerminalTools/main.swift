import Foundation
import TerminalCore
import TerminalRuntime

let environment = ProcessInfo.processInfo.environment
guard let terminalSocket = environment["VIRGY_TERMINAL_SOCKET"],
  let terminalCapability = environment["VIRGY_TERMINAL_CAPABILITY"]
else { exit(64) }

func terminalCall(_ params: [String: Any], socket: String) throws -> [String: Any] {
  let operation = try TerminalOperation.parse(params)
  let fd = try TerminalWire.endpoint(socket, listen: false)
  defer { close(fd) }
  let value = String(decoding: try JSONEncoder().encode(operation), as: UTF8.self)
  try TerminalWire.send(
    TerminalPacket(kind: "terminalTool/1", value: value, requestID: terminalCapability), to: fd)
  let reply = try TerminalWire.readPacket(fd)
  return ["isError": reply.kind != "ok", "content": [["type": "text", "text": reply.value]]]
}

while let line = readLine() {
  guard line.utf8.count <= 1_048_576,
    let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
    let id = message["id"], let method = message["method"] as? String
  else { continue }
  var response: [String: Any] = ["jsonrpc": "2.0", "id": id]
  let params = message["params"] as? [String: Any] ?? [:]
  switch method {
  case "initialize":
    response["result"] = [
      "protocolVersion": "2025-06-18", "capabilities": ["tools": [String: String]()],
      "serverInfo": ["name": "TerminalKit", "version": "1.0"],
    ]
  case "ping": response["result"] = [String: String]()
  case "tools/list":
    response["result"] = [
      "tools": TerminalTool.allCases.map {
        ["name": $0.rawValue, "description": $0.description, "inputSchema": $0.schema]
          as [String: Any]
      }
    ]
  case "tools/call":
    do { response["result"] = try terminalCall(params, socket: terminalSocket) } catch {
      let reason =
        "Invalid terminal arguments or expired connection. Do not repeat an unconfirmed write."
      response["result"] = ["isError": true, "content": [["type": "text", "text": reason]]]
    }
  default: response["error"] = ["code": -32601, "message": "Unknown method"]
  }
  if let data = try? JSONSerialization.data(withJSONObject: response) {
    FileHandle.standardOutput.write(data + Data([10]))
  }
}
