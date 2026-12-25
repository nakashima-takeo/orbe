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

    wire.sendRaw(Data(repeating: 0x78, count: (1 << 20) + 4096))

    wire.waitForDisconnect()
  }
}
