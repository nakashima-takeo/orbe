import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConfigStoreTests {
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
  }

  func testRegisteredPluginsKeepTheirSourceAndRegistrationOrder() throws {
    let folder = TestScratch.caseDir.appendingPathComponent(
      "registrations/config", isDirectory: true)
    var changes: [HarnessConfigChangeKind] = []
    let store = HarnessConfigStore.open(folder: folder)
    _ = store.addChangeObserver { changes.append($0) }
    let remote = try XCTUnwrap(HarnessPluginRemote(url: "https://github.com/acme/kit.git"))
    let registeredAt = HarnessConfigPersistence.storedInstant(Self.baseTime)
    let local = HarnessRegisteredPlugin(
      id: "zeta", source: .local(path: "/tmp/zeta"), registeredAt: registeredAt,
      updatedAt: registeredAt)
    var gitHub = HarnessRegisteredPlugin.GitHub(
      remote: remote, ref: .name("refs/heads/main"), subpath: "plugins/日本語 kit",
      marketplacePlugin: "Kit Tools", commit: String(repeating: "a", count: 40), autoUpdate: false)
    var kit = HarnessRegisteredPlugin(
      id: "kit", source: .gitHub(gitHub), registeredAt: registeredAt, updatedAt: registeredAt)
    let removed = HarnessRegisteredPlugin(
      id: "gone", source: .local(path: "/tmp/gone"), registeredAt: registeredAt,
      updatedAt: registeredAt)

    for plugin in [local, removed, kit] { try store.saveRegisteredPlugin(plugin) }
    gitHub.commit = String(repeating: "b", count: 40)
    gitHub.autoUpdate = true
    kit.source = .gitHub(gitHub)
    kit.updatedAt = HarnessConfigPersistence.storedInstant(Self.laterTime)
    try store.saveRegisteredPlugin(kit)
    XCTAssertTrue(try store.removeRegisteredPlugin("gone"))
    XCTAssertFalse(try store.removeRegisteredPlugin("gone"))
    XCTAssertEqual(changes, Array(repeating: .pluginRegistration, count: 6))
    XCTAssertEqual(store.registeredPlugins, [local, kit])
    store.close()

    let reopened = HarnessConfigStore.open(folder: folder)
    defer { reopened.close() }
    XCTAssertEqual(reopened.registeredPlugins, [local, kit])
  }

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

  func testExtensionCatalogPolicyMapsTrustAndDisabledPlugins() throws {
    let repo = try TempGitRepo(name: "policy-repo")
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.root))
    let store = HarnessConfigStore.open()
    try store.setPluginEnabled(false, for: "tools", scope: .global)

    XCTAssertEqual(
      store.snapshot().extensionCatalogPolicy(target: target, workspaceId: nil),
      .available(
        isRepositoryTrusted: false, registeredPlugins: [], disabledPlugins: ["tools"]))
    try store.setRepositoryTrust(scope: target.scope)
    try store.setPluginEnabled(true, for: "tools", scope: .workspace(Self.wsA))
    XCTAssertEqual(
      store.snapshot().extensionCatalogPolicy(target: target, workspaceId: Self.wsA),
      .available(isRepositoryTrusted: true, registeredPlugins: [], disabledPlugins: []))
    XCTAssertEqual(
      store.snapshot().extensionCatalogPolicy(target: nil, workspaceId: nil),
      .available(
        isRepositoryTrusted: false, registeredPlugins: [], disabledPlugins: ["tools"]),
      "リポジトリ外では信頼しない")

    store.close()
    guard
      case .unavailable = store.snapshot().extensionCatalogPolicy(target: target, workspaceId: nil)
    else { return XCTFail("設定 DB を使えないときは利用不可") }
  }
}
