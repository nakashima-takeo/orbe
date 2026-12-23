import XCTest

@testable import Orbe

/// workspace の「前回のベース」（`lastWorktreeBase`）の読み込み。壊れると、読めない値 1 つで workspace ごと失う。
/// 保存して読み直す往復は `WorkspacePersistenceTests` が持つ。
final class WorkspaceWorktreeBasePersistenceTests: OrbeTestCase {

  /// 項目の無い旧 JSON と、型の合わない値は「前回なし」として読み、workspace は失わない。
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
