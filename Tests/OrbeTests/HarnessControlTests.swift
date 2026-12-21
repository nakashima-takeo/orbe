import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `WindowController` のハーネスの 8 動詞（target 層）を、隔離された設定 DB で固定する。明示の `dir` の実在確認・
/// workspace の解決・workspace の rootPath が消えたときに親リポジトリへ遡上しないこと・設定 DB への即時永続化と解除・
/// 削除済みディレクトリの信頼の取消・設定 DB を使えないときと終了中の拒否。
///
/// 壊れると何が起きるか: 存在しない `--dir` のタイポが親の git リポジトリへ黙って解決される。`unset` が workspace の
/// 上書きを残す、または全体の既定を消してしまう。削除済みディレクトリの信頼が取り消せず DB に残り続ける。設定 DB を
/// 使えないときに一覧が空や偽の状態で成功する。終了処理中の書込が DB に届く。
@MainActor
final class HarnessControlTests: OrbeTestCase {
  private func makeController(rootPath: String) throws -> WindowController {
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: rootPath, activeTab: 0, tabs: [.terminal(cwd: rootPath)])
        ])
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

  func testReadVerbsCheckDirThenWorkspaceAndNeverClimbFromAMissingRoot() throws {
    let parent = try TempGitRepo(name: "parent")
    let missingRoot = parent.root + "/removed-workspace"
    let wc = try makeController(rootPath: missingRoot)
    defer { wc.finalizeHarnessForTermination() }

    let missingDir = wc.controlHarnessStatus(workspaceId: UUID(), dir: parent.root + "/nope")
    XCTAssertEqual(failure(missingDir)?.code, -32602, "dir の実在は workspace より先に検証する")
    XCTAssertEqual(
      failure(missingDir)?.message, "invalid dir: not an existing directory: \(parent.root)/nope")
    XCTAssertEqual(
      failure(wc.controlHarnessPluginList(workspaceId: nil, dir: parent.root + "/a.txt"))?.code,
      -32602, "通常ファイルは dir にできない")
    XCTAssertEqual(
      failure(wc.controlHarnessRoleList(workspaceId: UUID(), dir: nil))?.message,
      "workspace not found")

    let status = success(wc.controlHarnessStatus(workspaceId: nil, dir: nil))
    XCTAssertEqual(status["targetPath"] as? String, missingRoot, "dir の省略は workspace の rootPath")
    let repository = status["repository"] as? [String: Any]
    XCTAssertEqual(repository?["resolved"] as? Bool, false, "消えた rootPath から親リポジトリへ遡上しない")
    XCTAssertEqual(repository?["path"] as? String, missingRoot)
    XCTAssertEqual((status["config"] as? [String: Any])?["available"] as? Bool, true)

    let explicit = success(wc.controlHarnessPriorityList(workspaceId: nil, dir: parent.root))
    let resolved = explicit["repository"] as? [String: Any]
    XCTAssertEqual(resolved?["resolved"] as? Bool, true, "dir は workspace と独立に探索パスを決める")
    XCTAssertEqual((resolved?["scope"] as? [String: Any])?["kind"] as? String, "git")
    XCTAssertEqual(
      (explicit["workspace"] as? [String: Any])?["id"] as? String, wc.current.id.uuidString)
  }

  func testPluginAndPriorityWritesPersistAndUnsetRemovesOnlyTheirScope() throws {
    let repo = try TempGitRepo(name: "writes")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.finalizeHarnessForTermination() }
    let store = wc.harnessConfigStore
    let ws = wc.current.id

    _ = success(wc.controlHarnessPluginSet(plugin: "kit", enabled: .set(false), scope: .global))
    let enabled = success(
      wc.controlHarnessPluginSet(plugin: "kit", enabled: .set(true), scope: .workspace(nil)))
    XCTAssertEqual(enabled["workspaceId"] as? String, ws.uuidString, "nil はアクティブ WS")
    XCTAssertEqual(enabled["enabled"] as? Bool, true)
    XCTAssertEqual(enabled["globalEnabled"] as? Bool, false)
    XCTAssertEqual(store.snapshot().extensions.plugins.workspaceOverrides[ws], ["kit": true])
    let unset = success(
      wc.controlHarnessPluginSet(plugin: "kit", enabled: .clear, scope: .workspace(ws)))
    XCTAssertTrue(unset["workspaceOverride"] is NSNull, "上書きを外すと継承へ戻る")
    XCTAssertEqual(store.snapshot().extensions.plugins.globalDisabled, ["kit"], "全体の設定は残る")
    let global = success(wc.controlHarnessPluginSet(plugin: "kit", enabled: .clear, scope: .global))
    XCTAssertNil(global["workspaceOverride"], "global の応答は workspaceOverride を持たない")
    XCTAssertEqual(store.snapshot().extensions.plugins.globalDisabled, [])

    let chain = [HarnessFallbackCandidate(kind: .claude, model: "opus")]
    _ = success(wc.controlHarnessPrioritySet(role: nil, chain: .set(chain), scope: .global))
    _ = success(wc.controlHarnessPrioritySet(role: nil, chain: .set([]), scope: .workspace(ws)))
    _ = success(wc.controlHarnessPrioritySet(role: "gone", chain: .set(chain), scope: .global))
    let list = success(wc.controlHarnessPriorityList(workspaceId: nil, dir: nil))
    let defaultPriority = list["default"] as? [String: Any]
    XCTAssertEqual(defaultPriority?["source"] as? String, "workspace")
    XCTAssertEqual((defaultPriority?["workspaceOverride"] as? [Any])?.count, 0)
    let roles = list["roles"] as? [[String: Any]] ?? []
    XCTAssertEqual(roles.map { $0["role"] as? String }, ["gone"])
    XCTAssertEqual(roles.first?["catalogStatus"] as? String, "orphaned")

    _ = success(wc.controlHarnessPrioritySet(role: nil, chain: .clear, scope: .workspace(ws)))
    _ = success(wc.controlHarnessPrioritySet(role: "gone", chain: .clear, scope: .global))
    let fallback = store.snapshot().fallback
    XCTAssertNil(fallback.workspaceChains[ws], "WS の上書きを外す")
    XCTAssertEqual(fallback.globalChain, chain, "全体の既定は残る")
    XCTAssertTrue(fallback.globalRoleChains.isEmpty)
    XCTAssertEqual(
      failure(wc.controlHarnessPrioritySet(role: nil, chain: .clear, scope: .workspace(UUID())))?
        .code, -32004)
  }

  /// 設定 DB を使えないとき、`harness_status` だけが理由を添えて成功し、他の 7 動詞は空一覧や偽の状態を返さずに拒否する。
  func testOnlyStatusAnswersWhileTheConfigDatabaseIsUnavailable() throws {
    let repo = try TempGitRepo(name: "unavailable")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.finalizeHarnessForTermination() }
    wc.harnessConfigStore.close()

    let config = success(wc.controlHarnessStatus(workspaceId: nil, dir: nil))["config"]
    XCTAssertEqual((config as? [String: Any])?["available"] as? Bool, false)
    XCTAssertEqual((config as? [String: Any])?["unavailableReason"] as? String, "database closed")

    let refused: [(String, Result<Any, ControlError>)] = [
      ("plugin_list", wc.controlHarnessPluginList(workspaceId: nil, dir: nil)),
      ("role_list", wc.controlHarnessRoleList(workspaceId: nil, dir: nil)),
      ("priority_list", wc.controlHarnessPriorityList(workspaceId: nil, dir: nil)),
      ("trust_list", wc.controlHarnessTrustList()),
      ("plugin_set", wc.controlHarnessPluginSet(plugin: "kit", enabled: .clear, scope: .global)),
      ("priority_set", wc.controlHarnessPrioritySet(role: nil, chain: .clear, scope: .global)),
      ("trust_revoke", wc.controlHarnessTrustRevoke(path: repo.root, kind: nil)),
    ]
    for (verb, result) in refused {
      XCTAssertEqual(failure(result)?.code, -32000, verb)
      XCTAssertEqual(
        failure(result)?.message, "harness config database unavailable: database closed", verb)
    }
  }

  /// アプリの終了中は書込の 3 動詞を拒否し、設定 DB に何も書かない。
  func testWritesAreRefusedWhileTerminatingAndNothingIsPersisted() throws {
    let repo = try TempGitRepo(name: "terminating")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.finalizeHarnessForTermination() }
    let store = wc.harnessConfigStore
    let trusted = HarnessRepositoryScope.gitCommonDir("/gone/project/.git")!
    try store.setRepositoryTrust(scope: trusted)
    wc.harnessRuntime.markTerminating()

    let chain = [HarnessFallbackCandidate(kind: .claude, model: "opus")]
    let writes: [(String, Result<Any, ControlError>)] = [
      (
        "plugin_set",
        wc.controlHarnessPluginSet(plugin: "kit", enabled: .set(false), scope: .global)
      ),
      ("priority_set", wc.controlHarnessPrioritySet(role: nil, chain: .set(chain), scope: .global)),
      ("trust_revoke", wc.controlHarnessTrustRevoke(path: "/gone/project", kind: nil)),
    ]
    for (verb, result) in writes {
      XCTAssertEqual(failure(result)?.code, -32000, verb)
      XCTAssertEqual(failure(result)?.message, "application is terminating", verb)
    }
    let snapshot = store.snapshot()
    XCTAssertTrue(store.isAvailable, "前提: 設定 DB は開いたまま")
    XCTAssertEqual(snapshot.extensions.plugins.globalDisabled, [])
    XCTAssertEqual(snapshot.fallback.globalChain, [])
    XCTAssertTrue(store.isRepositoryTrusted(scope: trusted))
  }

  func testTrustListAndRevokeIncludingADeletedDirectory() throws {
    let repo = try TempGitRepo(name: "trust")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.finalizeHarnessForTermination() }
    let store = wc.harnessConfigStore
    let deleted = HarnessRepositoryScope.gitCommonDir("/gone/project/.git")!
    let both = "/gone/both"
    try store.setRepositoryTrust(scope: deleted, at: Date(timeIntervalSince1970: 1_700_000_000))
    try store.setRepositoryTrust(scope: HarnessRepositoryScope.directory(both)!)
    try store.setRepositoryTrust(scope: HarnessRepositoryScope.gitCommonDir(both)!)

    let listed = success(wc.controlHarnessTrustList())["repositories"] as? [[String: Any]] ?? []
    XCTAssertEqual(listed.map { $0["path"] as? String }, [both, both, "/gone/project/.git"])
    XCTAssertEqual(listed.last?["trustedAt"] as? String, "2023-11-14T22:13:20.000Z")

    XCTAssertEqual(
      failure(wc.controlHarnessTrustRevoke(path: both, kind: nil))?.message,
      "ambiguous trust scope for path: specify kind (git or directory)")
    let revoked = success(wc.controlHarnessTrustRevoke(path: "/gone/project", kind: .git))
    XCTAssertEqual(revoked["revoked"] as? Bool, true)
    XCTAssertEqual((revoked["scope"] as? [String: Any])?["path"] as? String, "/gone/project/.git")
    XCTAssertFalse(store.isRepositoryTrusted(scope: deleted))
    XCTAssertNil(revoked["stillTrustedScope"], "残る信頼が無ければキーを省く")
    XCTAssertEqual(
      success(wc.controlHarnessTrustRevoke(path: "/gone/project", kind: nil))["revoked"] as? Bool,
      false, "取り消し済みは冪等に revoked: false")
  }

  /// 同じリポジトリに `directory` と `git` の記録が併存するとき、`trust list` のパスで直接一致した記録だけを取り消し、
  /// なお効いている `git` の信頼を `stillTrustedScope` で返す。
  func testRevokeByDirectMatchReportsTheTrustStillInEffect() throws {
    let repo = try TempGitRepo(name: "coexist")
    let wc = try makeController(rootPath: repo.root)
    defer { wc.finalizeHarnessForTermination() }
    let store = wc.harnessConfigStore
    let gitScope = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.root)?.scope)
    let root = String(gitScope.path.dropLast("/.git".count))
    let directoryScope = try XCTUnwrap(HarnessRepositoryScope.directory(root))
    try store.setRepositoryTrust(scope: gitScope)
    try store.setRepositoryTrust(scope: directoryScope)

    let revoked = success(wc.controlHarnessTrustRevoke(path: root, kind: nil))
    XCTAssertEqual(revoked["revoked"] as? Bool, true)
    XCTAssertEqual((revoked["scope"] as? [String: Any])?["kind"] as? String, "directory")
    let still = revoked["stillTrustedScope"] as? [String: Any]
    XCTAssertEqual(still?["kind"] as? String, "git")
    XCTAssertEqual(still?["path"] as? String, gitScope.path)
    XCTAssertFalse(store.isRepositoryTrusted(scope: directoryScope))
    XCTAssertTrue(store.isRepositoryTrusted(scope: gitScope))
  }
}
