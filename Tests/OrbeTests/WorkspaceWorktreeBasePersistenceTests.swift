import XCTest

@testable import Orbe

final class WorkspaceWorktreeBasePersistenceTests: OrbeTestCase {

  func testMissingOrMalformedValueReadsAsNoPrevious() throws {
    let file = """
      {"version":\(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[\
      {"name":"a","rootPath":"/","activeTab":0,"tabs":[]},\
      {"name":"b","rootPath":"/","activeTab":0,"tabs":[],"lastWorktreeBase":42}]}
      """
    try Data(file.utf8).write(to: workspacesFile())
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    XCTAssertEqual(loaded.workspaces.map(\.name), ["a", "b"])
    XCTAssertEqual(loaded.workspaces.map(\.lastWorktreeBase), [nil, nil])
  }
}
