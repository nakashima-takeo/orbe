import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実行用カタログ（`HarnessCatalogRuntimeView.roleUnavailableReason(for:)`）と
/// `HarnessPromptComposer.previewRuntime` の被上書き役割理由一本化・ユーザー層不正優先を守る。
extension HarnessPromptComposerTests {
  private struct RoleReasonCase {
    let name: String
    let expected: String
    let note: String
  }

  /// 信頼済みリポジトリ定義に上書きされた有効ユーザー層役割は `previewRuntime` と
  /// `runtime.roleUnavailableReason(for:)` の両方で上書き無効理由を返し、
  /// ユーザー層側が不正定義の場合は不正理由が優先される。
  func testPreviewRuntimeRoleUnavailableReasonMatchesRuntimeAndPrioritizesInvalidUser() throws {
    let base = TestScratch.caseDir.appendingPathComponent("runtime-reasons", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)

    try writeRole(
      at: userRoot.appendingPathComponent("roles/over.md"), yaml: "description: u\n", body: "u")
    try writeRole(
      at: repo.appendingPathComponent(".orbe/roles/over.md"), yaml: "description: r\n", body: "r")
    try Data("broken".utf8).write(to: userRoot.appendingPathComponent("roles/broken-over.md"))
    try writeRole(
      at: repo.appendingPathComponent(".orbe/roles/broken-over.md"),
      yaml: "description: r-broken\n", body: "rb")
    try writeRole(
      at: repo.appendingPathComponent(".orbe/roles/repo-only.md"),
      yaml: "description: repo only\n", body: "ro")

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let seed = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repo.path, workspaceId: nil, configStore: store)
    let scope = try XCTUnwrap(seed.full.repositoryTarget?.scope)
    for name in ["over", "broken-over", "repo-only"] {
      let digest = try XCTUnwrap(
        seed.full.roles.first { $0.identity == .init(name: name, source: .repository) }?
          .digestSHA256)
      try store.setTrust(scope: scope, kind: .role, name: name, digestSHA256: digest)
    }

    let config = store.snapshot()
    let catalog = HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: repo.path, workspaceId: nil, config: config)

    let cases: [RoleReasonCase] = [
      RoleReasonCase(
        name: "over",
        expected: "ユーザー層の役割「over」は信頼済みリポジトリ定義で上書きされているため現在無効です。",
        note: "有効ユーザー層が信頼済みリポジトリ定義に上書きされた場合は被上書き理由を返す"),
      RoleReasonCase(
        name: "broken-over",
        expected: "ユーザー層の役割「broken-over」は定義が不正なため利用できません。",
        note: "ユーザー層側が不正定義の場合は被上書き理由より定義不正理由を優先する"),
      RoleReasonCase(
        name: "repo-only",
        expected: "ユーザー層の役割「repo-only」が見つかりません。",
        note: "ユーザー層不在でリポジトリ定義のみ存在するときは被上書きと誤報しない"),
    ]
    for item in cases {
      let id = HarnessRoleIdentity(name: item.name, source: .user)
      let runtimePreview = HarnessPromptComposer.previewRuntime(
        kind: .claude, target: .role(id), workspaceId: nil, catalog: catalog, config: config)
      XCTAssertEqual(runtimePreview.roleUnavailableReason, item.expected, item.note)
      XCTAssertEqual(
        catalog.runtime.roleUnavailableReason(for: id), runtimePreview.roleUnavailableReason)
    }
  }

  /// プレビューの利用不可理由は実行用カタログ基準で未信頼優先・被上書き・自層不完全・不在を出し分ける。
  func testPreviewUnavailableRoleReasonsFollowRuntimePriority() throws {
    let base = TestScratch.caseDir.appendingPathComponent("preview-reasons", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try writeRole(
      at: userRoot.appendingPathComponent("roles/over.md"), yaml: "description: u\n", body: "u")
    try writeRole(
      at: repo.appendingPathComponent(".orbe/roles/over.md"), yaml: "description: r\n", body: "r")
    try Data("broken".utf8).write(to: repo.appendingPathComponent(".orbe/roles/bad.md"))

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let seed = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repo.path, workspaceId: nil, configStore: store)
    let scope = try XCTUnwrap(seed.full.repositoryTarget?.scope)
    let overDigest = try XCTUnwrap(
      seed.full.roles.first { $0.identity == .init(name: "over", source: .repository) }?
        .digestSHA256)
    try store.setTrust(scope: scope, kind: .role, name: "over", digestSHA256: overDigest)

    let snap = store.snapshot()
    let repoCat = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: nil,
      userRoot: userRoot, config: snap)
    let badPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(.init(name: "bad", source: .repository)),
      workspaceId: nil, catalog: repoCat, config: snap)
    XCTAssertEqual(
      badPreview.roleUnavailableReason,
      "リポジトリ層の役割「bad」は未信頼のため利用できません。", "未信頼かつ構文不正では本番契約どおり未信頼優先")

    let overriddenPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(.init(name: "over", source: .user)),
      workspaceId: nil, catalog: repoCat, config: snap)
    XCTAssertEqual(
      overriddenPreview.roleUnavailableReason,
      "ユーザー層の役割「over」は信頼済みリポジトリ定義で上書きされているため現在無効です。")

    let badPathCat = loadRuntime(
      tabCwd: "relative/bad", workspaceRootPath: repo.path, workspaceId: nil,
      userRoot: userRoot, config: snap)
    let incompleteRepo = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(.init(name: "ghost", source: .repository)),
      workspaceId: nil, catalog: badPathCat, config: snap)
    XCTAssertEqual(
      incompleteRepo.roleUnavailableReason,
      "リポジトリ層の役割「ghost」はリポジトリ層の読み込みが不完全なため利用できません。")

    let missingUser = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(.init(name: "ghost", source: .user)),
      workspaceId: nil, catalog: badPathCat, config: snap)
    XCTAssertEqual(
      missingUser.roleUnavailableReason,
      "ユーザー層の役割「ghost」が見つかりません。", "反対層の不完全を誤報しない")
  }
}
