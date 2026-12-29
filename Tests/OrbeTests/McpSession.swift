import Darwin
import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

final class McpSession {
  struct Reply {
    let text: String
    let isError: Bool

    func json(file: StaticString = #filePath, line: UInt = #line) throws -> JSONValue {
      XCTAssertFalse(isError, text, file: file, line: line)
      return try JSONValue(json: Data(text.utf8), outerNest: JSONValue.messageNest)
    }
  }

  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let received = LockedBox(Data())
  private let isExited = LockedBox(false)
  private var lastId = 0

  init(env: [String: String] = ControlProcess.childEnv()) throws {
    process.executableURL = ControlProcess.executable("orbe-mcp")
    process.environment = env
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.terminationHandler = { [isExited] _ in isExited.set(true) }
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    output.fileHandleForReading.readabilityHandler = { [received] handle in
      let data = handle.availableData
      if data.isEmpty { handle.readabilityHandler = nil }
      received.mutate { $0.append(data) }
    }
    try process.run()
  }

  func stop() {
    if process.isRunning { process.terminate() }
  }

  func endInput() throws { try input.fileHandleForWriting.close() }

  func awaitExit(file: StaticString = #filePath, line: UInt = #line) -> Int32? {
    pumpMain(until: { isExited.get() }, "orbe-mcp が終わらない", file: file, line: line)
    return isExited.get() ? process.terminationStatus : nil
  }

  func send(_ method: String, _ params: [String: JSONValue] = [:]) throws -> Int {
    lastId += 1
    let request = JSONValue.object([
      "jsonrpc": .string("2.0"), "id": .number(Decimal(lastId)), "method": .string(method),
      "params": .object(params),
    ])
    try input.fileHandleForWriting.write(contentsOf: Data((request.compactText + "\n").utf8))
    return lastId
  }

  func sendCall(_ tool: String, _ arguments: [String: JSONValue] = [:]) throws -> Int {
    try send("tools/call", ["name": .string(tool), "arguments": .object(arguments)])
  }

  func hasResult(of id: Int) -> Bool { result(of: id) != nil }

  func awaitResult(
    of id: Int, file: StaticString = #filePath, line: UInt = #line
  ) throws -> [String: Any] {
    pumpMain(
      until: { hasResult(of: id) }, timeout: 20, "要求 \(id) の応答が来ない", file: file, line: line)
    return try XCTUnwrap(result(of: id), file: file, line: line)
  }

  func awaitReply(
    to id: Int, file: StaticString = #filePath, line: UInt = #line
  ) throws -> Reply {
    let result = try awaitResult(of: id, file: file, line: line)
    let content = try XCTUnwrap(result["content"] as? [[String: Any]], file: file, line: line)
    let text = try XCTUnwrap(content.first?["text"] as? String, file: file, line: line)
    return Reply(text: text, isError: result["isError"] as? Bool ?? false)
  }

  func call(
    _ tool: String, _ arguments: [String: JSONValue] = [:],
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> Reply {
    try awaitReply(to: sendCall(tool, arguments), file: file, line: line)
  }

  private func result(of id: Int) -> [String: Any]? {
    let received = received.get()
    guard let end = received.lastIndex(of: 0x0A) else { return nil }
    return received[..<end].split(separator: 0x0A).lazy
      .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
      .first { $0["id"] as? Int == id }?["result"] as? [String: Any]
  }
}

extension OrbeTestCase {
  func startMcpSession() throws -> McpSession {
    let session = try McpSession()
    addTeardownBlock { session.stop() }
    return session
  }
}
