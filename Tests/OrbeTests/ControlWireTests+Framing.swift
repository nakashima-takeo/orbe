import Foundation
import XCTest

@testable import Orbe

extension ControlWireTests {

  func testTwoRequestsInOneWriteGetTwoResponsesInOrder() {
    let wire = startWire(target: FakeControlTarget())

    let first = #"{"jsonrpc":"2.0","id":41,"method":"list_workspaces"}"#
    let second = #"{"jsonrpc":"2.0","id":42,"method":"list_tabs"}"#
    wire.sendRaw(Data("\(first)\n\(second)\n".utf8))

    XCTAssertEqual(wire.nextResponse()?["id"] as? Int, 41, "1 つ目の応答が先に返る")
    XCTAssertEqual(wire.nextResponse()?["id"] as? Int, 42, "2 つ目の応答が後に返る（順序を入れ替えない）")
  }

  func testRequestSplitAcrossWritesGetsOneResponse() {
    let wire = startWire(target: FakeControlTarget())

    wire.sendRaw(Data(#"{"jsonrpc":"2.0","id":43,"method":"list_wor"#.utf8))
    wire.sendRaw(Data("kspaces\"}\n".utf8))

    XCTAssertEqual(wire.nextResponse()?["id"] as? Int, 43, "分割されても 1 要求として組み直される")
    wire.barrier()
  }

  func testEmptyLinesProduceNoResponse() {
    let wire = startWire(target: FakeControlTarget())

    wire.sendRaw(Data("\n\n\n".utf8))

    wire.barrier()
  }

  func testOverlongLineWithoutNewlineDisconnects() {
    let wire = startWire(target: FakeControlTarget())

    wire.sendRaw(Data(repeating: 0x78, count: (8 << 20) + 4096))

    wire.waitForDisconnect()
  }

  func testDeeplyNestedRequestGetsAParseErrorAndTheConnectionStaysUsable() {
    let wire = startWire(target: FakeControlTarget())
    let nested = String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)

    wire.sendRaw(
      Data(#"{"jsonrpc":"2.0","id":44,"method":"list_tabs","params":{"a":\#(nested)}}"#.utf8)
        + Data([0x0A]))

    let error = wire.nextResponse()?["error"] as? [String: Any]
    XCTAssertEqual(error?["code"] as? Int, -32700)
    wire.barrier()
  }
}
