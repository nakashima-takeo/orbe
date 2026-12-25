import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話を動かすフォルダが無いときの、会話の開始と CLI の切替。
///
/// 壊れると何が起きるか: フォルダが無くて動かせない会話なのに、アダプタの導入が終わるまで待たせる。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testAConnectionWithoutItsFolderIsRejectedBeforeResolvingItsCLI() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("worktree", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let fake = Support.fakeLauncher()
    var resolved: [HarnessAgentKind] = []
    let options = Support.makeOptions(
      cwd: folder.path, kind: .codex,
      launcher: { kind in
        resolved.append(kind)
        return try await fake(kind)
      })
    let hub = try Support.awaitMain { try await HarnessHub.start(options) }
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say x")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    try FileManager.default.removeItem(at: folder)

    let missing = HarnessHubError.folderMissing(folder.path)
    XCTAssertEqual(
      try Support.awaitMain { await hub.handoffRoot(to: .claude) },
      .rejected(missing.localizedDescription))
    XCTAssertThrowsError(try Support.awaitMain { try await HarnessHub.start(options) }) {
      XCTAssertEqual($0 as? HarnessHubError, missing)
    }
    XCTAssertEqual(resolved, [.codex], "フォルダがある間の 1 回だけ")
  }
}
