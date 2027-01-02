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

  private func agySettings() throws -> [NSObject] {
    let settings = try XCTUnwrap(AgentRecordRoots.override).agySettingsURL
    return [
      try Data(contentsOf: settings) as NSData,
      try FileManager.default.attributesOfItem(atPath: settings.path) as NSDictionary,
    ]
  }

  func testEachLaunchRecordsWhetherTheDetectedAgyIsSupported() throws {
    let agy = try placeAgy("echo 1.5.32")
    let launcher = AgentLauncher()
    pumpMain(until: { verifiedPath == agy }, "1.5.32 の agy を記録する")
    XCTAssertEqual(versionArguments, ["--version"])

    for unreadable in ["echo unknown", "echo 1.5.31; exit 1"] {
      _ = try placeAgy(unreadable)
      let relaunched = AgentLauncher()
      pumpMain(
        until: {
          relaunched.refreshDetection()
          return versionArguments.count >= 2
        }, "\(unreadable): 次の検出で版を確かめ直す")
      XCTAssertEqual(verifiedPath, agy, "\(unreadable): 版を読めない間は、記録を変えない")
    }

    _ = try placeAgy("echo 1.5.31")
    let downgraded = AgentLauncher()
    pumpMain(until: { verifiedPath == nil }, "古い版と分かれば記録を消す")
    withExtendedLifetime((launcher, downgraded)) {}
  }

  func testAnUnsupportedAgyIsRecordedOnceItIsUpdatedInPlace() throws {
    _ = try placeAgy("echo 1.5.31")
    let launcher = AgentLauncher()
    pumpMain(until: { versionArguments == ["--version"] }, "前提: 古い版を確かめた")

    let agy = try placeAgy("echo 1.5.32")
    pumpMain(
      until: {
        launcher.refreshDetection()
        return verifiedPath == agy
      }, "Orbe を開いたまま更新された agy を、次の検出で記録する")
  }

  @MainActor
  func testAgyStartsAndResumesInAWorktreeWithTheTrustOfItsRepository() throws {
    let agy = try placeAgy("echo 1.6.7")
    let repo = try TempGitRepo()
    let worktree = repo.addWorktree("feature", branch: "feature")
    let repository = try realPath(repo.root)
    try trustInAgy(repository)
    let wc = try makeController(AppStateFile(preferredLanguage: "ja", verifiedAgyPath: agy))
    let command = { (open: () throws -> Int) in
      let settings = try self.agySettings()
      let tabId = try open()
      XCTAssertEqual(try self.agySettings(), settings, "利用者の agy の設定は、読むだけで書かない")
      return try XCTUnwrap(wc.session.store.listedTab(id: tabId)?.terminalBody?.launch.command)
    }
    let restore = { (sessionId: String) in
      try XCTUnwrap(
        wc.session.restoreDormantTab(
          .terminal(cwd: worktree, agent: AgentSession(command: "agy", sessionId: sessionId)),
          intoWorkspaceAt: 0)
      ).tab.id
    }
    let start = { (folder: String) in
      try command {
        try wc.session.controlSpawnAgent(
          command: "agy", workspaceId: nil, cwd: folder, prompt: "頼み", openedByJob: false
        ).get().tabId
      }
    }
    let asking = "\(agy) --dangerously-skip-permissions"
    let real = try realPath(worktree)
    let trusting = #"\#(asking) --settings '{"trustedWorkspaces":["\#(real)"]}'"#

    let inFront = try command { try restore("s-1") }
    let behind = try restore("s-2")
    let instructed = try command {
      _ = try wc.session.controlSendInstruction(
        SendInstructionRequest(tabId: behind, text: "続けて", requestId: UUID()))
      return behind
    }
    XCTAssertFalse(
      wc.agentLauncher.hasResolvedCatalog, "前提: Orbe を開いた直後で、agy の版を確かめ直していない")
    XCTAssertEqual(inFront, "\(trusting) --conversation s-1")
    XCTAssertEqual(instructed, "\(trusting) --conversation s-2 -i '続けて'")

    pumpMain(until: { wc.agentLauncher.hasResolvedCatalog }, "agy の検出")
    XCTAssertEqual(try start(worktree), "\(trusting) -i '頼み'")
    let here = try command {
      wc.launchDefaultAgent()
      return try XCTUnwrap(wc.activeTab).id
    }
    XCTAssertEqual(here, trusting, "フォルダを指定しないと、選択中のタブのフォルダで始まる")
    XCTAssertEqual(try start(repo.root), "\(asking) -i '頼み'", "本体のリポジトリを信頼するかは、agy が自分で判断する")

    try trustInAgy("/elsewhere")
    XCTAssertEqual(try start(worktree), "\(asking) -i '頼み'", "本体のリポジトリの信頼を取り消した後")

    try trustInAgy(repository)
    AppStatePersistence.update { $0.verifiedAgyPath = "/elsewhere/agy" }
    XCTAssertEqual(try start(worktree), "\(asking) -i '頼み'", "版を確かめたのは、別の agy")
  }
}
