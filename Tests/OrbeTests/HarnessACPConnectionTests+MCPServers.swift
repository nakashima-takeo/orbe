import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ACP の `mcpServers` 送信形（stdio は `type` なし、HTTP は `type: "http"` と空でも `headers`）と、
/// `mcpCapabilities.http` を広告しないアダプタへの HTTP サーバーの事前除外を守る。
///
/// 壊れると何が起きるか: `claude`・`codex` が `headers` 欠落や未対応方式を理由にセッション起動ごと拒否する、
/// 除外したサーバーが接続ログに残らず利用者が気づけない。
extension HarnessACPConnectionTests {
  private static let externalServers = [
    HarnessACPMCPServer(
      name: "local", command: "/bin/cat", args: ["-u"], env: [.init(name: "K", value: "v")]),
    .http(name: "remote", url: "https://example.com/mcp"),
    .http(name: "tokened", url: "https://example.com/t", headers: [.init(name: "X-A", value: "b")]),
  ]

  private struct MCPCapabilityCase {
    let name: String
    let arguments: [String]
    let sendsHTTP: Bool
  }

  func testHTTPServersAreSentOnlyWhenAdapterAdvertisesHTTP() throws {
    let cases = [
      MCPCapabilityCase(name: "none", arguments: [], sendsHTTP: false),
      MCPCapabilityCase(name: "http", arguments: ["--mcp-http"], sendsHTTP: true),
      MCPCapabilityCase(
        name: "number", arguments: ["--mcp-capabilities-json", #"{"http":1}"#], sendsHTTP: false),
      MCPCapabilityCase(
        name: "explicit-false",
        arguments: ["--mcp-capabilities-json", #"{"http":false,"sse":true}"#], sendsHTTP: false),
    ]
    for item in cases {
      let dump = TestScratch.caseDir.appendingPathComponent("\(item.name).json").path
      let conn = try HarnessTestSupport.awaitResult {
        try await HarnessACPConnection.start(
          HarnessTestSupport.makeOptions(
            arguments: item.arguments + ["--dump-session", dump], mcpServers: Self.externalServers),
          events: HarnessTestSupport.makeEvents()
        )
      }
      defer { HarnessTestSupport.closeConnection(conn) }
      let sent = try HarnessTestSupport.readJSON(atPath: dump)["params"]?["mcpServers"]?.arrayValue
      XCTAssertEqual(
        sent?.compactMap { $0["name"]?.stringValue },
        item.sendsHTTP ? ["local", "remote", "tokened"] : ["local"], item.name)
      XCTAssertEqual(
        conn.info.excludedHTTPMCPServers, item.sendsHTTP ? [] : ["remote", "tokened"], item.name)
    }
  }

  func testWireFormatOmitsStdioTypeAndAlwaysCarriesHTTPHeaders() {
    XCTAssertEqual(
      Self.externalServers.map(\.jsonValue),
      [
        .object([
          "name": .string("local"), "command": .string("/bin/cat"), "args": .array([.string("-u")]),
          "env": .array([.object(["name": .string("K"), "value": .string("v")])]),
        ]),
        .object([
          "type": .string("http"), "name": .string("remote"),
          "url": .string("https://example.com/mcp"), "headers": .array([]),
        ]),
        .object([
          "type": .string("http"), "name": .string("tokened"),
          "url": .string("https://example.com/t"),
          "headers": .array([.object(["name": .string("X-A"), "value": .string("b")])]),
        ]),
      ])
  }
}
