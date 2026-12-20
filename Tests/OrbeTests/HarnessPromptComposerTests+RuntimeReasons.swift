import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 合成プレビューの役割の利用不可理由が、実行時の継続判定（`HarnessExtensionRuntimeView.resolveRoleForResume`）と
/// 同じ規則・同じ文言になることを守る。
extension HarnessPromptComposerTests {
  private struct RoleReasonCase {
    let identity: HarnessRoleIdentity
    let expected: String
    let note: String
  }

  /// 信頼済みリポジトリでは、リポジトリ層の定義へ切り替わったユーザー層の役割を継続できない理由を返し、
  /// 未信頼リポジトリでは、リポジトリ層の役割を信頼されていない理由で拒否する。
  func testPreviewRoleUnavailableReasonsMatchRuntimeResume() throws {
    let base = TestScratch.caseDir.appendingPathComponent("runtime-reasons", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try writeRoles(in: userRoot, #"{"over": {"description": "u", "instructions": "u"}}"#)
    try writeRoles(
      in: repo.appendingPathComponent(".orbe"),
      #"{"over": {"description": "r"}, "repo-only": {"description": "repo only"}}"#)
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.path))

    let untrustedCases = [
      RoleReasonCase(
        identity: .init(name: "repo-only", source: .repository),
        expected: "リポジトリが信頼されていないため、リポジトリ層の役割「repo-only」は継続できません。",
        note: "未信頼リポジトリの役割は継続できない"),
      RoleReasonCase(
        identity: .init(name: "ghost", source: .user),
        expected: "役割「ghost」が見つかりません。", note: "どの層にもない役割"),
    ]
    try assertReasons(untrustedCases, userRoot: userRoot, repo: repo, config: store.snapshot())

    try store.setRepositoryTrust(scope: target.scope)
    let trustedCases = [
      RoleReasonCase(
        identity: .init(name: "over", source: .user),
        expected: "ユーザー層の役割「over」はリポジトリ層の定義に切り替わっているため継続できません。",
        note: "信頼済みリポジトリの同名定義へはすり替えない"),
      RoleReasonCase(
        identity: .init(name: "repo-only", source: .user),
        expected: "ユーザー層の役割「repo-only」はリポジトリ層の定義に切り替わっているため継続できません。",
        note: "ユーザー層にない名前もリポジトリ層の定義へすり替えない"),
    ]
    try assertReasons(trustedCases, userRoot: userRoot, repo: repo, config: store.snapshot())
  }

  private func assertReasons(
    _ cases: [RoleReasonCase], userRoot: URL, repo: URL, config: HarnessConfigSnapshot
  ) throws {
    let catalog = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: nil, userRoot: userRoot,
      config: config)
    for item in cases {
      let preview = HarnessPromptComposer.previewRuntime(
        kind: .claude, target: .role(item.identity), workspaceId: nil, catalog: catalog,
        config: config)
      XCTAssertEqual(preview.roleUnavailableReason, item.expected, item.note)
      guard case .unavailable(let reason) = catalog.runtime.resolveRoleForResume(item.identity)
      else { return XCTFail("\(item.identity.name): 実行時も継続できない") }
      XCTAssertEqual(reason, preview.roleUnavailableReason, item.note)
    }
  }
}
