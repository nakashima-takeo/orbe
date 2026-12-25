import XCTest

@testable import Orbe

extension OrbeMcpProcessTests {
  func testOnlyToolsThatChangeNothingAndReturnAtOnceDeclareReadOnly() {
    let readOnly: Set = [
      "list_workspaces", "list_tabs", "list_agents", "session_log",
    ]
    let tools = ControlProcess.mcpToolsList()
    XCTAssertTrue(
      readOnly.isSubset(of: tools.compactMap { $0["name"] as? String }), "読むだけのツールが tools/list に無い")
    for tool in tools {
      let name = tool["name"] as? String ?? ""
      let annotations = tool["annotations"] as? [String: Bool]
      if readOnly.contains(name) {
        XCTAssertEqual(annotations, ["readOnlyHint": true], name)
      } else {
        XCTAssertNil(tool["annotations"], "\(name) は注釈を付ける基準に当たらないので注釈を持たない")
      }
    }
  }
}
