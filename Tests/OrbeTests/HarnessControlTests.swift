import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessControlTests: OrbeTestCase {
  private func makeController(
    rootPath: String, background: [String] = []
  ) throws -> WindowController {
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: ([rootPath] + background).map {
          WorkspaceState(name: "main", rootPath: $0, activeTab: 0, tabs: [.terminal(cwd: $0)])
        })
    ).write(to: workspacesFile())
    return WindowController(window: OrbeWindowFake())
  }

  private func success(
    _ result: Result<Any, ControlError>, file: StaticString = #filePath, line: UInt = #line
  ) -> [String: Any] {
    switch result {
    case .success(let value): return value as? [String: Any] ?? [:]
    case .failure(let error):
      XCTFail("失敗: \(error.code) \(error.message)", file: file, line: line)
      return [:]
    }
  }

  private func failure(_ result: Result<Any, ControlError>) -> ControlError? {
    if case .failure(let error) = result { return error }
    return nil
  }

  private func registrationChanges(
    _ wc: WindowController, folder: String
  ) throws -> [(String, Result<Any, ControlError>)] {
    let session = wc.session
    return try HarnessEngineTestSupport.awaitMain {
      [
        ("plugin_register", await session.controlHarnessPluginRegister(.folder(folder))),
        ("plugin_update", await session.controlHarnessPluginUpdate(plugin: "kit")),
        (
          "plugin_auto_update_set",
          await session.controlHarnessPluginAutoUpdateSet(plugin: "kit", enabled: true)
        ),
        ("plugin_unregister", await session.controlHarnessPluginUnregister(plugin: "kit")),
      ]
    }
  }

  func testReadVerbsCheckDirThenWorkspaceAndNeverClimbFromAMissingRoot() throws {
    let parent = try TempGitRepo(name: "parent")
    let missingRoot = parent.root + "/removed-workspace"
    let wc = try makeController(rootPath: missingRoot)
    defer { wc.session.finalizeHarnessForTermination() }

    let missingDir = wc.session.controlHarnessStatus(
      workspaceId: UUID(), dir: parent.root + "/nope")
    XCTAssertEqual(failure(missingDir)?.code, -32602, "dir の実在は workspace より先に検証する")
    XCTAssertEqual(
      failure(missingDir)?.message, "invalid dir: not an existing directory: \(parent.root)/nope")
    XCTAssertEqual(
      failure(wc.session.controlHarnessPluginList(workspaceId: nil, dir: parent.root + "/a.txt"))?
        .code,
      -32602, "通常ファイルは dir にできない")
    XCTAssertEqual(
      failure(wc.session.controlHarnessAgentList(workspaceId: UUID(), dir: nil))?.message,
      "workspace not found")

    let status = success(wc.session.controlHarnessStatus(workspaceId: nil, dir: nil))
    XCTAssertEqual(status["targetPath"] as? String, missingRoot, "dir の省略は workspace の rootPath")
    let repository = status["repository"] as? [String: Any]
    XCTAssertEqual(repository?["resolved"] as? Bool, false, "消えた rootPath から親リポジトリへ遡上しない")
    XCTAssertEqual(repository?["path"] as? String, missingRoot)
    XCTAssertEqual((status["config"] as? [String: Any])?["available"] as? Bool, true)

    let explicit = success(wc.session.controlHarnessAgentList(workspaceId: nil, dir: parent.root))
    let resolved = explicit["repository"] as? [String: Any]
    XCTAssertEqual(resolved?["resolved"] as? Bool, true, "dir は workspace と独立に探索パスを決める")
    XCTAssertEqual((resolved?["scope"] as? [String: Any])?["kind"] as? String, "git")
    XCTAssertEqual(
      (explicit["workspace"] as? [String: Any])?["id"] as? String, wc.current.id.uuidString)
  }

  func testPluginWritesPersistAndUnsetRemovesOnlyTheirScope() throws {
    let repo = try TempGitRepo(name: "writes")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let store = wc.harnessConfigStore
    let ws = wc.current.id

    _ = success(
      wc.session.controlHarnessPluginSet(plugin: "kit", enabled: .set(false), scope: .global))
    let enabled = success(
      wc.session.controlHarnessPluginSet(plugin: "kit", enabled: .set(true), scope: .workspace(nil))
    )
    XCTAssertEqual(enabled["workspaceId"] as? String, ws.uuidString, "nil はアクティブ WS")
    XCTAssertEqual(enabled["enabled"] as? Bool, true)
    XCTAssertEqual(enabled["globalEnabled"] as? Bool, false)
    XCTAssertEqual(store.snapshot().extensions.plugins.workspaceOverrides[ws], ["kit": true])
    let unset = success(
      wc.session.controlHarnessPluginSet(plugin: "kit", enabled: .clear, scope: .workspace(ws)))
    XCTAssertTrue(unset["workspaceOverride"] is NSNull, "上書きを外すと継承へ戻る")
    XCTAssertEqual(store.snapshot().extensions.plugins.globalDisabled, ["kit"], "全体の設定は残る")
    let global = success(
      wc.session.controlHarnessPluginSet(plugin: "kit", enabled: .clear, scope: .global))
    XCTAssertNil(global["workspaceOverride"], "global の応答は workspaceOverride を持たない")
    XCTAssertEqual(store.snapshot().extensions.plugins.globalDisabled, [])

    XCTAssertEqual(
      failure(
        wc.session.controlHarnessPluginSet(
          plugin: "kit", enabled: .clear, scope: .workspace(UUID())))?
        .code, -32004)
  }

  func testPrioritySetReplacesWholeChainAndEmptyChainClearsIt() throws {
    let repo = try TempGitRepo(name: "priority")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let chain = [
      HarnessFallbackCandidate(kind: .claude, model: "opus", note: "設計"),
      HarnessFallbackCandidate(kind: .codex, model: "gpt-5"),
    ]
    let expected = [
      ["cli": "claude", "model": "opus", "note": "設計"], ["cli": "codex", "model": "gpt-5"],
    ]

    let set = success(wc.session.controlHarnessPrioritySet(chain: chain))
    XCTAssertEqual(set["ok"] as? Bool, true)
    XCTAssertEqual(set["chain"] as? [[String: String]], expected)
    XCTAssertEqual(
      success(wc.session.controlHarnessPriorityList())["chain"] as? [[String: String]], expected)

    let noted = success(wc.session.controlHarnessPriorityNoteSet(key: chain[1].key, note: "実装"))
    let notedChain = [
      expected[0], ["cli": "codex", "model": "gpt-5", "note": "実装"],
    ]
    XCTAssertEqual(noted["chain"] as? [[String: String]], notedChain)
    XCTAssertEqual(
      success(wc.session.controlHarnessPriorityList())["chain"] as? [[String: String]], notedChain)
    let absent = HarnessFallbackCandidateKey(kind: .agy, model: "gemini")
    let refused = failure(wc.session.controlHarnessPriorityNoteSet(key: absent, note: "x"))
    XCTAssertEqual(refused?.code, -32004)
    XCTAssertEqual(refused?.message, "candidate not found in priority list: agy:gemini")

    _ = success(wc.session.controlHarnessPrioritySet(chain: []))
    XCTAssertEqual((success(wc.session.controlHarnessPriorityList())["chain"] as? [Any])?.count, 0)
    XCTAssertEqual(wc.harnessConfigStore.snapshot().globalFallbackPriority, [])
  }

  func testOnlyStatusAnswersWhileTheConfigDatabaseIsUnavailable() throws {
    let repo = try TempGitRepo(name: "unavailable")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    wc.harnessConfigStore.close()

    let config = success(wc.session.controlHarnessStatus(workspaceId: nil, dir: nil))["config"]
    XCTAssertEqual((config as? [String: Any])?["available"] as? Bool, false)
    XCTAssertEqual((config as? [String: Any])?["unavailableReason"] as? String, "database closed")

    let candidate = HarnessFallbackCandidate(kind: .claude, model: "opus")
    let refused: [(String, Result<Any, ControlError>)] = [
      ("plugin_list", wc.session.controlHarnessPluginList(workspaceId: nil, dir: nil)),
      ("agent_list", wc.session.controlHarnessAgentList(workspaceId: nil, dir: nil)),
      ("priority_list", wc.session.controlHarnessPriorityList()),
      ("trust_list", wc.session.controlHarnessTrustList()),
      (
        "plugin_set",
        wc.session.controlHarnessPluginSet(plugin: "kit", enabled: .clear, scope: .global)
      ),
      ("priority_set", wc.session.controlHarnessPrioritySet(chain: [])),
      (
        "priority_note_set", wc.session.controlHarnessPriorityNoteSet(key: candidate.key, note: nil)
      ),
      ("trust_revoke", wc.session.controlHarnessTrustRevoke(path: repo.root, kind: nil)),
    ]
    let registrations = try registrationChanges(wc, folder: repo.root)
    for (verb, result) in refused + registrations {
      XCTAssertEqual(failure(result)?.code, -32000, verb)
      XCTAssertEqual(
        failure(result)?.message, "harness config database unavailable: database closed", verb)
    }
  }

  func testWritesAreRefusedWhileTerminatingAndNothingIsPersisted() throws {
    let repo = try TempGitRepo(name: "terminating")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let store = wc.harnessConfigStore
    let trusted = HarnessRepositoryScope.gitCommonDir("/gone/project/.git")!
    try store.setRepositoryTrust(scope: trusted)
    wc.harnessRuntime.markTerminating()

    let chain = [HarnessFallbackCandidate(kind: .claude, model: "opus")]
    let writes: [(String, Result<Any, ControlError>)] = [
      (
        "plugin_set",
        wc.session.controlHarnessPluginSet(plugin: "kit", enabled: .set(false), scope: .global)
      ),
      ("priority_set", wc.session.controlHarnessPrioritySet(chain: chain)),
      (
        "priority_note_set", wc.session.controlHarnessPriorityNoteSet(key: chain[0].key, note: "設計")
      ),
      ("trust_revoke", wc.session.controlHarnessTrustRevoke(path: "/gone/project", kind: nil)),
    ]
    let registrations = try registrationChanges(wc, folder: repo.root)
    for (verb, result) in writes + registrations {
      XCTAssertEqual(failure(result)?.code, -32000, verb)
      XCTAssertEqual(failure(result)?.message, "application is terminating", verb)
    }
    let snapshot = store.snapshot()
    XCTAssertTrue(store.isAvailable, "前提: 設定 DB は開いたまま")
    XCTAssertEqual(snapshot.extensions.plugins.globalDisabled, [])
    XCTAssertEqual(snapshot.fallback.globalChain, [])
    XCTAssertTrue(store.trustedRepositories().contains { $0.scope == trusted })
  }

  func testTrustListAndRevokeIncludingADeletedDirectory() throws {
    let repo = try TempGitRepo(name: "trust")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let store = wc.harnessConfigStore
    let deleted = HarnessRepositoryScope.gitCommonDir("/gone/project/.git")!
    let both = "/gone/both"
    try store.setRepositoryTrust(scope: deleted, at: Date(timeIntervalSince1970: 1_700_000_000))
    try store.setRepositoryTrust(scope: HarnessRepositoryScope.directory(both)!)
    try store.setRepositoryTrust(scope: HarnessRepositoryScope.gitCommonDir(both)!)

    let listed =
      success(wc.session.controlHarnessTrustList())["repositories"] as? [[String: Any]] ?? []
    XCTAssertEqual(listed.map { $0["path"] as? String }, [both, both, "/gone/project/.git"])
    XCTAssertEqual(listed.last?["trustedAt"] as? String, "2023-11-14T22:13:20.000Z")

    XCTAssertEqual(
      failure(wc.session.controlHarnessTrustRevoke(path: both, kind: nil))?.message,
      "ambiguous trust scope for path: specify kind (git or directory)")
    let revoked = success(wc.session.controlHarnessTrustRevoke(path: "/gone/project", kind: .git))
    XCTAssertEqual(revoked["revoked"] as? Bool, true)
    XCTAssertEqual((revoked["scope"] as? [String: Any])?["path"] as? String, "/gone/project/.git")
    XCTAssertFalse(store.trustedRepositories().contains { $0.scope == deleted })
    XCTAssertNil(revoked["stillTrustedScope"], "残る信頼が無ければキーを省く")
    XCTAssertEqual(
      success(wc.session.controlHarnessTrustRevoke(path: "/gone/project", kind: nil))["revoked"]
        as? Bool,
      false, "取り消し済みは冪等に revoked: false")
  }

  func testTheBasisOfTrustIsReportedAndOutlivesARevocation() throws {
    let repo = try TempGitRepo(name: "workspace")
    let library = try TempGitRepo(name: "library")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let store = wc.harnessConfigStore
    func repository(_ dir: String) -> [String: Any] {
      success(wc.session.controlHarnessStatus(workspaceId: nil, dir: dir))["repository"]
        as? [String: Any] ?? [:]
    }
    func scope(_ path: String) throws -> HarnessRepositoryScope {
      try XCTUnwrap(HarnessRepositoryTarget.resolve(path: path)).scope
    }

    XCTAssertEqual(repository(repo.root)["trusted"] as? Bool, true)
    XCTAssertEqual(repository(repo.root)["trustedBy"] as? String, "workspace")
    XCTAssertNil(repository(repo.root)["trustedAt"])
    XCTAssertEqual(repository(library.root)["trusted"] as? Bool, false)
    XCTAssertNil(repository(library.root)["trustedBy"])
    try store.setRepositoryTrust(
      scope: try scope(library.root), at: Date(timeIntervalSince1970: 1_700_000_000))
    XCTAssertEqual(repository(library.root)["trustedBy"] as? String, "record")
    XCTAssertEqual(repository(library.root)["trustedAt"] as? String, "2023-11-14T22:13:20.000Z")

    XCTAssertNil(
      success(wc.session.controlHarnessTrustRevoke(path: library.root, kind: nil))[
        "stillTrustedScope"])
    try store.setRepositoryTrust(scope: try scope(repo.root))
    for revoked in [true, false] {
      let result = success(wc.session.controlHarnessTrustRevoke(path: repo.root, kind: nil))
      XCTAssertEqual(result["revoked"] as? Bool, revoked)
      let still = result["stillTrustedScope"] as? [String: Any]
      XCTAssertEqual(still?["path"] as? String, try scope(repo.root).path, "\(revoked)")
      XCTAssertEqual(still?["trustedBy"] as? String, "workspace", "\(revoked)")
      XCTAssertNil(still?["trustedAt"])
    }
    XCTAssertNil(
      success(wc.session.controlHarnessTrustRevoke(path: repo.root + "/gone", kind: nil))[
        "stillTrustedScope"], "実在しないパスから親のリポジトリへ遡らない")
    XCTAssertEqual(
      success(wc.session.controlHarnessTrustList())["repositories"] as? [[String: String]], [])
  }

  func testEveryListedWorkspaceIsTrustedOnlyWhileItIsThere() throws {
    let repo = try TempGitRepo(name: "workspace")
    let background = try TempGitRepo(name: "background")
    let moved = try TempGitRepo(name: "moved")
    let wc = try makeController(rootPath: repo.root, background: [background.root])
    defer { wc.session.finalizeHarnessForTermination() }
    func trusted() -> [String] {
      [HomeFolder.url.path, repo.root, background.root, moved.root].filter {
        let status = success(wc.session.controlHarnessStatus(workspaceId: nil, dir: $0))
        return (status["repository"] as? [String: Any])?["trusted"] as? Bool == true
      }
    }
    let id = wc.workspaces[1].id

    XCTAssertEqual(trusted(), [HomeFolder.url.path, repo.root, background.root])
    _ = success(wc.session.controlSetWorkspaceRoot(workspaceId: id, rootPath: moved.root))
    XCTAssertEqual(trusted(), [HomeFolder.url.path, repo.root, moved.root])
    _ = success(wc.session.controlRemoveWorkspace(workspaceId: id))
    XCTAssertEqual(trusted(), [HomeFolder.url.path, repo.root])
    wc.harnessConfigStore.close()
    XCTAssertEqual(trusted(), [HomeFolder.url.path, repo.root], "設定 DB を使えなくても続く")
  }
}
