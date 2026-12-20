import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス設定 DB のリポジトリ単位の信頼とプラグイン有効／無効の 3 表——永続往復、グローバルと workspace の
/// 解決順、workspace 削除時の掃除、変更通知、拡張カタログ読込ポリシーへの写像——を守る。
///
/// 壊れると何が起きるか。再起動でリポジトリの信頼が失われて `.orbe/` の拡張が読まれなくなる、workspace の上書きが
/// グローバルの無効化を覆せない、削除した workspace の上書きが残り続ける、または設定 DB の故障時に未信頼の
/// リポジトリ拡張が読まれる。
extension HarnessConfigStoreTests {
  /// リポジトリ信頼は `(kind, path)` 単位で保存・取消でき、再オープンで生 UTF-8 昇順に復元する。
  func testRepositoryTrustRoundTripRevokeAndSort() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("repo-trust/config", isDirectory: true)
    let gitScope = try XCTUnwrap(HarnessRepositoryScope.gitCommonDir("/tmp/b/.git"))
    let dirScope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/a"))
    let otherScope = try XCTUnwrap(HarnessRepositoryScope.directory("/tmp/c"))
    var changes: [HarnessConfigChangeKind] = []

    let store = HarnessConfigStore.open(folder: folder)
    _ = store.addChangeObserver { changes.append($0) }
    try store.setRepositoryTrust(scope: gitScope, at: Self.baseTime)
    try store.setRepositoryTrust(scope: dirScope, at: Self.baseTime)
    try store.setRepositoryTrust(scope: otherScope, at: Self.baseTime)
    try store.setRepositoryTrust(scope: dirScope, at: Self.laterTime)
    XCTAssertTrue(try store.revokeRepositoryTrust(scope: otherScope))
    XCTAssertFalse(try store.revokeRepositoryTrust(scope: otherScope))
    XCTAssertEqual(changes, Array(repeating: .trust, count: 6), "書き込みごとに信頼の変更を通知する")
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(try quarantinedNames(for: folder), [])
    XCTAssertEqual(
      reopened.trustedRepositories(),
      [
        HarnessTrustedRepository(
          scope: dirScope, trustedAt: HarnessConfigPersistence.storedInstant(Self.laterTime)),
        HarnessTrustedRepository(
          scope: gitScope, trustedAt: HarnessConfigPersistence.storedInstant(Self.baseTime)),
      ],
      "種別、パスの順に昇順")
    XCTAssertTrue(reopened.isRepositoryTrusted(scope: gitScope))
    XCTAssertFalse(reopened.isRepositoryTrusted(scope: otherScope))
  }

  /// プラグインは既定で有効。グローバルの無効化は行として、再有効化は行削除として保存し、workspace の上書きは
  /// グローバルの設定を両向きに覆す。上書きの解除と workspace 削除でグローバル継承へ戻る。
  func testPluginEnablementResolvesGlobalAndWorkspaceOverrides() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("plugins/config", isDirectory: true)
    var changes: [HarnessConfigChangeKind] = []
    let store = HarnessConfigStore.open(folder: folder)
    _ = store.addChangeObserver { changes.append($0) }

    XCTAssertEqual(
      store.resolvePluginEnablement(for: "tools", workspaceId: Self.wsA),
      HarnessResolvedPluginEnablement(
        isEnabled: true, isGloballyEnabled: true, workspaceOverride: nil))

    try store.setPluginEnabled(false, for: "tools", scope: .global)
    try store.setPluginEnabled(false, for: "lint", scope: .global)
    try store.setPluginEnabled(true, for: "lint", scope: .global)
    try store.setPluginEnabled(true, for: "tools", scope: .workspace(Self.wsA))
    try store.setPluginEnabled(false, for: "docs", scope: .workspace(Self.wsA))
    try store.setPluginEnabled(false, for: "docs", scope: .workspace(Self.wsB))
    XCTAssertEqual(changes, Array(repeating: .pluginEnablement, count: 6))
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(try quarantinedNames(for: folder), [])
    XCTAssertEqual(reopened.snapshot().extensions.plugins.globalDisabled, ["tools"], "再有効化は行削除")
    XCTAssertEqual(reopened.disabledPlugins(workspaceId: nil), ["tools"])
    XCTAssertEqual(reopened.disabledPlugins(workspaceId: Self.wsA), ["docs"])
    XCTAssertEqual(
      reopened.resolvePluginEnablement(for: "tools", workspaceId: Self.wsA),
      HarnessResolvedPluginEnablement(
        isEnabled: true, isGloballyEnabled: false, workspaceOverride: true),
      "workspace の有効化がグローバルの無効化を覆す")
    XCTAssertEqual(
      reopened.resolvePluginEnablement(for: "docs", workspaceId: Self.wsA),
      HarnessResolvedPluginEnablement(
        isEnabled: false, isGloballyEnabled: true, workspaceOverride: false))

    XCTAssertTrue(try reopened.removeWorkspacePluginOverride(for: "tools", workspaceId: Self.wsA))
    XCTAssertFalse(try reopened.removeWorkspacePluginOverride(for: "tools", workspaceId: Self.wsA))
    XCTAssertEqual(
      reopened.disabledPlugins(workspaceId: Self.wsA), ["tools", "docs"], "解除でグローバル継承へ戻る")

    try reopened.deleteWorkspaceData(workspaceId: Self.wsA)
    let plugins = reopened.snapshot().extensions.plugins
    XCTAssertNil(plugins.workspaceOverrides[Self.wsA], "workspace 削除で上書きを掃除する")
    XCTAssertEqual(plugins.workspaceOverrides[Self.wsB], ["docs": false], "他の workspace は残す")
  }

  /// 拡張カタログ読込ポリシーは、対象リポジトリの信頼と workspace 単位の無効化を反映し、設定 DB を使えないときは
  /// 信頼も無効化も持たない利用不可として返す。
  func testExtensionCatalogPolicyMapsTrustAndDisabledPlugins() throws {
    let repo = try TempGitRepo(name: "policy-repo")
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.root))
    let store = HarnessConfigStore.open()
    try store.setPluginEnabled(false, for: "tools", scope: .global)

    XCTAssertEqual(
      store.snapshot().extensionCatalogPolicy(target: target, workspaceId: nil),
      .available(isRepositoryTrusted: false, disabledPlugins: ["tools"]))
    try store.setRepositoryTrust(scope: target.scope)
    try store.setPluginEnabled(true, for: "tools", scope: .workspace(Self.wsA))
    XCTAssertEqual(
      store.snapshot().extensionCatalogPolicy(target: target, workspaceId: Self.wsA),
      .available(isRepositoryTrusted: true, disabledPlugins: []))
    XCTAssertEqual(
      store.snapshot().extensionCatalogPolicy(target: nil, workspaceId: nil),
      .available(isRepositoryTrusted: false, disabledPlugins: ["tools"]),
      "リポジトリ外では信頼しない")

    store.close()
    guard
      case .unavailable = store.snapshot().extensionCatalogPolicy(target: target, workspaceId: nil)
    else { return XCTFail("設定 DB を使えないときは利用不可") }
  }
}
