import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  private func untrusted(_ folder: String) throws -> HarnessHubError {
    .repositoryUntrusted(try XCTUnwrap(HarnessRepositoryTarget.resolve(path: folder)))
  }

  func testNoCLIStartsInAnUntrustedFolder() throws {
    let provider = StubHarnessContextProvider()
    provider.trustsFolder = false
    var resolved: [HarnessAgentKind] = []
    let fake = Support.fakeLauncher()
    for kind in HarnessAgentKind.allCases {
      let options = Support.makeOptions(
        kind: kind,
        launcher: { kind in
          resolved.append(kind)
          return try await fake(kind)
        }, contextProvider: provider)
      XCTAssertThrowsError(try Support.awaitMain { try await HarnessHub.start(options) }) {
        XCTAssertEqual($0 as? HarnessHubError, try? untrusted(options.cwd))
      }
    }
    XCTAssertEqual(resolved, [], "CLI の解決より前に止める")
  }

  func testTrustRevokedWhileTheCLIIsResolvedStopsTheLaunch() throws {
    let provider = StubHarnessContextProvider()
    let started = TestScratch.caseDir.appendingPathComponent("started").path
    let options = Support.makeOptions(
      launcher: { _ in
        provider.trustsFolder = false
        return HarnessAdapterCommand(executable: "/usr/bin/touch", arguments: [started])
      }, contextProvider: provider)

    XCTAssertThrowsError(try Support.awaitMain { try await HarnessHub.start(options) }) {
      XCTAssertEqual($0 as? HarnessHubError, try? untrusted(options.cwd))
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: started))
  }

  func testSwitchingTheCLIAndStartingAChildReportTheLostTrust() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    let options = Support.makeOptions(contextProvider: provider)
    let hub = try Support.awaitMain { try await HarnessHub.start(options) }
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["worker": Support.fake(.claude)])
    let message = try untrusted(options.cwd).localizedDescription
    provider.trustsFolder = false

    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": "!say x"]))
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertTrue(
      Support.messages(in: hub, sessionId: "s1").contains(message)
        || hub.entries(forSession: "s1").contains { "\($0)".contains(message) },
      "親へ理由を返す: \(hub.entries(forSession: "s1"))")

    XCTAssertEqual(
      try Support.awaitMain { await hub.handoffRoot(to: .codex) }, .rejected(message))
  }

  func testTheReasonNamesThePathAndTheSetting() throws {
    let repo = try TempGitRepo(name: "library")
    let folder = TestScratch.caseDir.appendingPathComponent("plain", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.root))
    let git = HarnessHubError.repositoryUntrusted(target).localizedDescription
    XCTAssertTrue(git.hasPrefix("信頼していないリポジトリです: "), git)
    XCTAssertTrue(git.contains("設定の「リポジトリの信頼」"), git)
    XCTAssertTrue(git.contains((target.worktreeRoot as NSString).abbreviatingWithTildeInPath), git)
    XCTAssertTrue(
      try untrusted(folder.path).localizedDescription.hasPrefix("信頼していないフォルダです: "))
  }
}
