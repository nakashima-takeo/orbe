import Foundation
import XCTest

@testable import Orbe

final class ControlWireTests: OrbeTestCase {
  static let workspace = FakeControlTarget.workspaceId.uuidString

  private var wire: ControlWire?

  override func tearDown() {
    wire?.teardown()
    wire = nil
    super.tearDown()
  }

  func startWire(target: FakeControlTarget) -> ControlWire {
    let w = ControlWire(target: target)
    wire = w
    return w
  }

  func startWireWithoutTarget() -> ControlWire {
    let w = ControlWire(target: nil)
    wire = w
    return w
  }

  func errorCode(_ response: [String: Any]?) -> Int? {
    (response?["error"] as? [String: Any])?["code"] as? Int
  }

  func testSuccessEnvelopeCarriesResultAndNoError() {
    let fake = FakeControlTarget()
    fake.workspaces = [["id": 1, "name": "main"]]
    let wire = startWire(target: fake)

    wire.send(["jsonrpc": "2.0", "id": 11, "method": "list_workspaces"])
    let response = wire.nextResponse()

    XCTAssertEqual(response?["jsonrpc"] as? String, "2.0", "エンベロープは JSON-RPC 2.0 を名乗る")
    XCTAssertEqual(response?["id"] as? Int, 11, "id は送ったものをそのまま返す")
    XCTAssertNotNil(response?["result"], "成功は result を持つ")
    XCTAssertNil(response?["error"], "成功応答に error を同居させない")
    let result = response?["result"] as? [String: Any]
    XCTAssertEqual((result?["workspaces"] as? [[String: Any]])?.count, 1, "result は target の戻りを包む")
  }

  func testFailureEnvelopeCarriesErrorAndNoResult() {
    let wire = startWire(target: FakeControlTarget())

    wire.send(["jsonrpc": "2.0", "id": 12, "method": "harness_role_list"])
    let response = wire.nextResponse()

    XCTAssertEqual(response?["jsonrpc"] as? String, "2.0")
    XCTAssertEqual(response?["id"] as? Int, 12, "失敗でも id は返す（クライアントが要求と対応づける）")
    XCTAssertNil(response?["result"], "失敗応答に result を同居させない")
    let error = response?["error"] as? [String: Any]
    XCTAssertEqual(error?["code"] as? Int, -32601, "未知 method は -32601")
    XCTAssertNotNil(error?["message"] as? String, "error は message を持つ")
  }

  func testMissingIdStillAnswersWithNullId() {
    let wire = startWire(target: FakeControlTarget())

    wire.send(["jsonrpc": "2.0", "method": "list_workspaces"])
    let response = wire.nextResponse()

    XCTAssertTrue(response?["id"] is NSNull, "id 無しの要求への応答は id: null")
    XCTAssertNotNil(response?["result"], "id が無くても応答は返す")
  }

  func testUnknownMethodIsMethodNotFoundEvenWithoutWindow() {
    let wire = startWireWithoutTarget()

    wire.send(["jsonrpc": "2.0", "id": 15, "method": "teleport_tab"])
    let response = wire.nextResponse()

    XCTAssertEqual(errorCode(response), -32601, "ウィンドウの有無で未知 method の語彙を変えない")
  }

  func testAVerbWithoutItsReceiverIsRefusedBeforeItsParamsAreRead() {
    let wire = startWireWithoutTarget()
    let verbs = [
      ("list_tabs", "application is terminating"), ("get_tab_text", "application is terminating"),
      ("harness_status", "application is terminating"),
      ("harness_plugin_update", "application is terminating"), ("open_file", "no window"),
      ("open_diff", "no window"), ("completion_accept", "no window"),
    ]

    for (id, (method, message)) in verbs.enumerated() {
      let response = wire.request(id: id, method: method)

      XCTAssertEqual(errorCode(response), -32000, method)
      XCTAssertEqual(
        (response?["error"] as? [String: Any])?["message"] as? String, message, method)
    }
  }

  func testCompletionSilentMethodsStaySilentWithoutTarget() {
    let wire = startWireWithoutTarget()

    wire.send([
      "jsonrpc": "2.0", "id": 17, "method": "completion_update",
      "params": ["buffer": "l", "cursor": 1],
    ])
    wire.send(["jsonrpc": "2.0", "id": 18, "method": "completion_end", "params": [:]])

    wire.barrier()
  }

  func testBrokenJsonIsParseError() {
    let wire = startWire(target: FakeControlTarget())

    wire.sendRaw(Data("{\"method\": \n".utf8))
    let response = wire.nextResponse()

    XCTAssertEqual(errorCode(response), -32700, "壊れた JSON は -32700。黙って捨てるとクライアントがハングする")
    XCTAssertTrue(response?["id"] is NSNull, "読めない行から id は取れないので null")

    wire.sendRaw(Data([0x7B, 0x22, 0x61, 0x22, 0x3A, 0x22, 0xFF, 0xFE, 0x22, 0x7D, 0x0A]))
    XCTAssertEqual(errorCode(wire.nextResponse()), -32700, "不正 UTF-8 は -32700")
  }

  func testTopLevelScalarIsParseError() {
    let wire = startWire(target: FakeControlTarget())

    wire.sendRaw(Data("42\n".utf8))

    XCTAssertEqual(errorCode(wire.nextResponse()), -32700, "最上位スカラは JSON テキストとして読めない扱い")
  }

  func testJsonArrayIsInvalidRequest() {
    let wire = startWire(target: FakeControlTarget())

    wire.sendRaw(Data("[1,2]\n".utf8))
    let response = wire.nextResponse()

    XCTAssertEqual(errorCode(response), -32600, "配列は読めている＝parse error ではなく invalid request")
    XCTAssertTrue(response?["id"] is NSNull, "配列に id は無いので null")
  }

  func testObjectWithoutMethodIsInvalidRequestAndKeepsId() {
    let wire = startWire(target: FakeControlTarget())

    wire.send(["jsonrpc": "2.0", "id": 19, "params": ["tabId": 1]])
    let response = wire.nextResponse()

    XCTAssertEqual(errorCode(response), -32600, "method 欠落は invalid request")
    XCTAssertEqual(response?["id"] as? Int, 19, "オブジェクトからは id が取れるので返す")
  }

  func testConnectionSurvivesInvalidLine() {
    let wire = startWire(target: FakeControlTarget())

    wire.sendRaw(Data("not json\n".utf8))
    XCTAssertEqual(errorCode(wire.nextResponse()), -32700)

    wire.send(["jsonrpc": "2.0", "id": 20, "method": "list_workspaces"])
    let response = wire.nextResponse()

    XCTAssertEqual(response?["id"] as? Int, 20, "不正行の後も同じ接続で応答が返る")
    XCTAssertNotNil(response?["result"])
  }
}
