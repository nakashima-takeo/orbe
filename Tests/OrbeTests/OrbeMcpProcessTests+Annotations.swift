import XCTest

@testable import Orbe

/// `tools/list` のツールが添える MCP の注釈。
extension OrbeMcpProcessTests {
  func testOnlyToolsThatChangeNothingAndReturnNoCapturedContentDeclareReadOnly() {
    let readOnly: Set = [
      "list_workspaces", "list_tabs", "list_agents", "session_log", "job_guide", "job_list",
      "job_dry_run", "job_plan_list", "job_run_list", "calendar_list", "job_resource_list",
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
