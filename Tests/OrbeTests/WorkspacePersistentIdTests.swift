import XCTest

@testable import Orbe

final class WorkspacePersistentIdTests: OrbeTestCase {
  private func write(_ workspaces: [String], top extra: String = "") throws {
    let json =
      #"{"version":\#(WorkspacePersistence.version),"activeWorkspace":0,"#
      + #""workspaces":[\#(workspaces.joined(separator: ","))]\#(extra)}"#
    try Data(json.utf8).write(to: workspacesFile())
  }

  private func workspace(_ name: String, extra: String = "") -> String {
    #"{"name":"\#(name)","rootPath":"/tmp/\#(name)","activeTab":0,"tabs":[{"kind":"terminal","cwd":"/tmp"}]\#(extra)}"#
  }

  func testWorkspacesWithoutAPersistentIdEachGetADistinctOne() throws {
    try write([workspace("alpha"), workspace("bravo")])

    let loaded = try XCTUnwrap(WorkspacePersistence.load(), "workspace の ID が無くてもファイルは読める")

    XCTAssertEqual(loaded.workspaces.map(\.name), ["alpha", "bravo"], "workspace 構成は欠けない")
    XCTAssertNotEqual(
      loaded.workspaces[0].id, loaded.workspaces[1].id,
      "振った ID は workspace ごとに別")
  }

  func testUnreadablePersistentIdIsReplacedOnlyForThatWorkspace() throws {
    let kept = UUID()
    try write([
      workspace("broken", extra: #","persistentId":"oops""#),
      workspace("kept", extra: #","persistentId":"\#(kept.uuidString)""#),
    ])

    let loaded = try XCTUnwrap(
      WorkspacePersistence.load(), "1 つの workspace の ID が読めなくてもファイルは読める")

    XCTAssertEqual(loaded.workspaces.map(\.name), ["broken", "kept"])
    XCTAssertEqual(loaded.workspaces[1].id, kept, "読める ID はそのまま保つ")
    XCTAssertNotEqual(loaded.workspaces[0].id, kept)
  }

  func testHomeFieldsAreReadAndUnreadableOnesFallBackToNone() throws {
    let home = UUID()
    try write([workspace("alpha")], top: #","homeWorkspaceId":"\#(home.uuidString)""#)
    XCTAssertEqual(try XCTUnwrap(WorkspacePersistence.load()).homeWorkspaceId, home)

    try write([workspace("alpha")], top: #","homeWorkspaceId":42,"homeSelected":"oops""#)
    let loaded = try XCTUnwrap(WorkspacePersistence.load(), "読めない値でもファイルは読める")
    XCTAssertNil(loaded.homeWorkspaceId)
    XCTAssertNil(loaded.homeSelected)
    XCTAssertEqual(loaded.workspaces.map(\.name), ["alpha"])
  }
}
