import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension AgentLauncherTests {
  private var versionRuns: URL { TestScratch.caseDir.appendingPathComponent("version-runs.log") }

  private var versionArguments: [String] {
    ((try? String(contentsOf: versionRuns, encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
  }

  private var verifiedPath: String? { AppStatePersistence.load()?.verifiedAgyPath }

  private func placeAgy(_ body: String) throws -> String {
    let dir = TestScratch.caseDir.appendingPathComponent("agy-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let agy = dir.appendingPathComponent("agy")
    try "#!/bin/sh\necho \"$*\" >> '\(versionRuns.path)'\n\(body)\n"
      .write(to: agy, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path)
    try Data().write(to: versionRuns)
    ShellPATH.shared = FixedShellPATH("\(dir.path):/usr/bin:/bin")
    return agy.path
  }

  private func trustInAgy(_ folder: String) throws {
    let settings = try XCTUnwrap(AgentRecordRoots.override).agySettingsURL
    try FileManager.default.createDirectory(
      at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(["trustedWorkspaces": [folder]]).write(to: settings)
  }

  func testEachLaunchRecordsWhetherTheDetectedAgyIsSupported() throws {
    let agy = try placeAgy("echo 1.5.32")
    let launcher = AgentLauncher()
    pumpMain(until: { verifiedPath == agy }, "1.5.32 を記録する")
    XCTAssertEqual(versionArguments, ["--version"])

    for unreadable in ["echo unknown", "echo 1.5.31; exit 1"] {
      _ = try placeAgy(unreadable)
      let relaunched = AgentLauncher()
      pumpMain(
        until: {
          relaunched.refreshDetection()
          return versionArguments.count >= 2
        }, "\(unreadable): 次の検出で確かめ直す")
      XCTAssertEqual(verifiedPath, agy, "\(unreadable): 読めない間は、記録を変えない")
    }

    _ = try placeAgy("echo 1.5.31")
    let downgraded = AgentLauncher()
    pumpMain(until: { verifiedPath == nil }, "古い版と分かれば消す")
    withExtendedLifetime((launcher, downgraded)) {}
  }

  @MainActor
  func testAgyStartsAndResumesInAWorktreeWithTheTrustOfItsRepository() throws {
    let agy = try placeAgy("echo 1.6.7")
    let repo = try TempGitRepo()
    let worktree = repo.addWorktree("feature", branch: "feature")
    let wc = try makeController()
    pumpMain(until: { verifiedPath == agy }, "agy の検出と版の確かめ")
    let command = { (tabId: Int) in
      try XCTUnwrap(wc.session.store.listedTab(id: tabId)?.terminalBody?.launch.command)
    }
    let start = { (folder: String) in
      try command(
        wc.session.controlSpawnAgent(
          command: "agy", workspaceId: nil, cwd: folder, prompt: "頼み", openedByJob: false
        ).get().tabId)
    }
    let asking = "\(agy) --dangerously-skip-permissions"
    let real = try realPath(worktree)
    let trusting = #"\#(asking) --settings '{"trustedWorkspaces":["\#(real)"]}'"#

    XCTAssertEqual(try start(worktree), "\(asking) -i '頼み'", "信頼していないリポジトリ")
    try trustInAgy(repo.root)
    XCTAssertEqual(try start(worktree), "\(trusting) -i '頼み'")
    XCTAssertEqual(try start(repo.root), "\(asking) -i '頼み'", "本体")

    let resumed = try wc.session.controlResumeAgent(
      command: "agy", sessionId: "s-1", workspaceId: nil, cwd: worktree, openedByJob: false
    ).get()
    XCTAssertEqual(try command(resumed.tabId), "\(trusting) --conversation s-1")

    let dormant = try XCTUnwrap(
      wc.session.restoreDormantTab(
        .terminal(cwd: worktree, agent: AgentSession(command: "agy", sessionId: "s-2")),
        intoWorkspaceAt: 0)
    ).tab
    _ = try wc.session.controlSendInstruction(
      SendInstructionRequest(tabId: dormant.id, text: "続けて", requestId: UUID()))
    XCTAssertEqual(try command(dormant.id), "\(trusting) --conversation s-2 -i '続けて'")

    AppStatePersistence.update { $0.verifiedAgyPath = nil }
    XCTAssertEqual(try start(worktree), "\(asking) -i '頼み'", "版を確かめていない agy")
  }
}
