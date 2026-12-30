import Foundation
import OrbeTerminalWire
import XCTest

final class TerminalReportWireTests: OrbeTestCase {
  func testAProgramStatusKeepsThePublishedForm() throws {
    let published = """
      {"reports":[{"programStatus":{"state":"blocked","kind":"permission","app":"claude-code",\
      "message":"承認","receivedAt":1.5}},{"programStatus":{"state":"clear","receivedAt":2}}]}
      """
    let status = ProgramStatus(
      state: .blocked, kind: .permission, app: "claude-code", message: "承認")
    let reports: [TerminalReport] = [
      .programStatus(status, receivedAt: Date(timeIntervalSince1970: 1.5)),
      .programStatus(ProgramStatus(state: .clear), receivedAt: Date(timeIntervalSince1970: 2)),
    ]

    XCTAssertEqual(read(published), .reports(reports))
    let written = try XCTUnwrap(HostMessage.reports(reports).frames.first?.payload)
    XCTAssertEqual(try object(Data(written)), try object(Data(published.utf8)))
  }

  func testAReportThatCannotBeReadIsSkippedWithoutAffectingTheRest() {
    let hook = TerminalReport.hook(Data("{}".utf8))
    for skipped in [
      "1", "{}", #"{"later":{}}"#, #"{"hook":1}"#, #"{"programStatus":{}}"#,
      #"{"programStatus":{"state":"later"}}"#,
    ] {
      XCTAssertEqual(
        read(#"{"reports":[\#(skipped),{"hook":"e30="}]}"#), .reports([hook]), skipped)
    }
    let unreadableItems =
      #"{"state":"blocked","kind":"later","app":1,"message":1,"receivedAt":"1","later":1}"#
    XCTAssertEqual(
      read(#"{"reports":[{"programStatus":\#(unreadableItems)}]}"#),
      .reports([.programStatus(ProgramStatus(state: .blocked), receivedAt: nil)]))
  }

  private func read(_ json: String) -> HostMessage? {
    HostMessage(Frame(kind: 146, payload: Array(json.utf8)))
  }

  private func object(_ json: Data) throws -> NSDictionary {
    try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? NSDictionary)
  }
}
