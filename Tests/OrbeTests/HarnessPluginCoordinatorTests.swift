import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessPluginCoordinatorTests: OrbeTestCase {
  func testRegisteredRepositoryIsUpdatedToTheNewCommitAndRemovedWhenUnregistered() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("Review Kit")
    try remote.skill("review", body: "最初の本文")
    let first = remote.publish()

    let plugin = try registerAll(remote, env)
    XCTAssertEqual(plugin.map(\.id), ["review-kit"])
    XCTAssertEqual(env.skillBody("review-kit:review"), "最初の本文")
    XCTAssertEqual(packages(), ["review-kit/\(first)"])
    let unchanged = try finish(env.coordinator.update("review-kit"))
    XCTAssertEqual(unchanged, HarnessPluginUpdateResult(previousCommit: first, commit: first))

    let folder = try XCTUnwrap(plugin.first?.location?.folder)
    try FileManager.default.removeItem(atPath: folder)
    XCTAssertNil(env.skillBody("review-kit:review"))
    _ = try finish(env.coordinator.update("review-kit"))
    XCTAssertEqual(env.skillBody("review-kit:review"), "最初の本文", "消えた版は、更新で取り直す")

    try remote.skill("review", body: "次の本文")
    try remote.marketplace(#"{"name":"acme","plugins":[{"name":"other","source":"./other"}]}"#)
    let second = remote.publish()
    let updated = try finish(env.coordinator.update("review-kit"))
    XCTAssertEqual(updated, HarnessPluginUpdateResult(previousCommit: first, commit: second))
    XCTAssertEqual(env.skillBody("review-kit:review"), "次の本文")
    pumpMain(until: { self.packages() == ["review-kit/\(second)"] }, "古い版の回収")

    try env.coordinator.unregister("review-kit")
    XCTAssertNil(env.skillBody("review-kit:review"))
    pumpMain(until: { self.packages().isEmpty && self.stagings().isEmpty }, "版の回収")
  }

  func testSelectedMarketplaceItemsAreRegisteredFromTheirFolders() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    for name in ["sales", "legal"] { try remote.skill("draft", body: name, in: "plugins/\(name)") }
    try remote.repository.write(
      ".cursor-plugin/marketplace.json",
      #"{"name":"acme","plugins":[{"name":"legal","source":"plugins/legal"}]}"#)
    remote.publish()
    let single = try fetch(remote.url, env)
    XCTAssertNil(
      env.coordinator.selectionRequired(for: single), "登録できる項目が 1 つだけなら、選択を求めない")
    env.coordinator.discard(single)
    try remote.repository.write(
      "catalog.json",
      """
      {"name":"acme","metadata":{"pluginRoot":"./plugins"},"plugins":[
        {"name":"sales","source":"./plugins/sales"},
        {"name":"outside","source":"../outside"},
        {"name":"missing","source":"./plugins/missing"},
        {"name":"elsewhere","source":{"source":"github","repo":"acme/other"}}
      ]}
      """)
    try ExtensionCatalogFixture.symlink(
      remote.repository.dir.appendingPathComponent(".claude-plugin/marketplace.json"),
      toPath: "../catalog.json")
    remote.publish()

    let fetched = try fetch(remote.url, env)
    let choices = try XCTUnwrap(env.coordinator.selectionRequired(for: fetched))
    XCTAssertEqual(choices.map(\.name), ["sales", "outside", "missing", "elsewhere", "legal"])
    XCTAssertEqual(
      choices.map(\.obstacle),
      [nil, .folderMissing, .folderMissing, .otherSource("acme/other"), nil])
    let report = try finish(
      env.coordinator.register(
        fetched, plugins: ["sales", "legal", "missing"], autoUpdate: false, mode: .detached,
        progress: HarnessPluginProgress()))

    XCTAssertEqual(report.registered.map(\.id), ["sales", "legal"])
    XCTAssertEqual(
      report.failed,
      [.init(name: "missing", error: .itemUnavailable(.folderMissing))])
    XCTAssertEqual(env.skillBody("sales:draft"), "sales")
    XCTAssertEqual(env.skillBody("legal:draft"), "legal")
    pumpMain(until: { self.stagings().isEmpty }, "作業場所の回収")

    let again = try fetch("ssh://git@github.com/Acme/Kit", env)
    XCTAssertEqual(
      env.coordinator.choices(in: again)?.filter { $0.obstacle == .registered }.map(\.name),
      ["sales", "legal"])
  }

  func testRepositoryContentsNeitherReachOutsideThePackageNorRun() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    let outside = TestScratch.caseDir.appendingPathComponent("outside", isDirectory: true)
    try ExtensionCatalogFixture.skill(in: outside, "secret")
    try remote.skill("inside", in: "real")
    let source = remote.repository.dir
    try ExtensionCatalogFixture.symlink(
      source.appendingPathComponent("skills/inside"), toPath: "../real/skills/inside")
    try ExtensionCatalogFixture.symlink(
      source.appendingPathComponent("skills/secret"),
      toPath: outside.appendingPathComponent("skills/secret").path)
    let overlapping = try object("planted", in: remote)
    let target = try object(outside.path, in: remote)
    try remote.repository.addSubmodule("module")
    for args in [
      ["add", "-A"],
      ["update-index", "--add", "--cacheinfo", "120000,\(target),Overlap"],
      ["update-index", "--add", "--cacheinfo", "100644,\(overlapping),overlap/planted.txt"],
      ["commit", "-qm", "crafted"], ["push", "-q", remote.bare, "HEAD:refs/heads/main"],
    ] {
      XCTAssertTrue(remote.repository.git(args).isSuccess, args.joined(separator: " "))
    }

    let hooks = TestScratch.caseDir.appendingPathComponent("user-hooks", isDirectory: true)
    let ran = TestScratch.caseDir.appendingPathComponent("hook-ran").path
    try ExtensionCatalogFixture.executable(
      at: hooks.appendingPathComponent("post-checkout"), ": > '\(ran)'")
    remote.configureGit(["core.hooksPath": hooks.path])

    let registered = try registerAll(remote, env)

    XCTAssertFalse(FileManager.default.fileExists(atPath: ran), "利用者の git のフックを実行しない")
    let id = try XCTUnwrap(registered.first?.id)
    XCTAssertEqual(env.skillBody("\(id):inside"), "本文")
    XCTAssertNil(env.skillBody("\(id):secret"))
    let folder = try XCTUnwrap(registered.first?.location?.folder)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: outside.path), ["skills"])
    XCTAssertEqual(
      (try? FileManager.default.contentsOfDirectory(atPath: "\(folder)/module")) ?? [], [])
    XCTAssertFalse(FileManager.default.fileExists(atPath: "\(folder)/.git"))
  }

  func testLocalFolderIsReadInPlaceAndKeptWhenUnregistered() throws {
    let env = makeEnv()
    let folder = TestScratch.caseDir.appendingPathComponent("My Plugin", isDirectory: true)
    try ExtensionCatalogFixture.skill(in: folder, "review", body: "最初の本文")

    let plugin = try finish(env.coordinator.registerLocal(folder.path))
    XCTAssertEqual(plugin.id, "my-plugin")
    try ExtensionCatalogFixture.skill(in: folder, "review", body: "編集後の本文")
    try ExtensionCatalogFixture.write(
      #"{"name":"renamed"}"#, to: folder.appendingPathComponent(".claude-plugin/plugin.json"))
    XCTAssertEqual(env.skillBody("my-plugin:review"), "編集後の本文")
    try env.configStore.setPluginEnabled(false, for: "my-plugin", scope: .global)
    XCTAssertNil(env.skillBody("my-plugin:review"))

    let alias = TestScratch.caseDir.appendingPathComponent("alias")
    try ExtensionCatalogFixture.symlink(alias, to: folder)
    XCTAssertThrowsError(try finish(env.coordinator.registerLocal(alias.path))) {
      XCTAssertEqual($0 as? HarnessPluginError, .alreadyRegistered("my-plugin"))
    }
    try env.coordinator.unregister("my-plugin")
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    XCTAssertFalse(
      env.configStore.snapshot().resolvePluginEnablement(for: "my-plugin", workspaceId: nil)
        .isEnabled, "無効の設定は、登録を解除しても残る")
  }

  @MainActor
  struct Env {
    let runtime: HarnessRuntime

    var configStore: HarnessConfigStore { runtime.configStore }
    var coordinator: HarnessPluginCoordinator { runtime.pluginCoordinator }

    func makeProvider() -> HarnessContextProvider {
      runtime.hubRegistry.makeContextProvider(
        tabCwd: nil, workspaceRootPath: HomeFolder.url.path, workspaceId: UUID())
    }

    func skillBody(_ name: String) -> String? {
      guard case .available(let skill) = makeProvider().resolveSkill(name: name) else { return nil }
      return skill.body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  func makeEnv() -> Env {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    addTeardownBlock { @MainActor in runtime.finalizeForTermination() }
    return Env(runtime: runtime)
  }

  func makeWindow() throws -> (controller: WindowController, env: Env) {
    let workspace = WorkspaceState(
      name: "main", rootPath: TestScratch.caseDir.path, activeTab: 0, tabs: [])
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0, workspaces: [workspace])
    ).write(to: workspacesFile())
    let controller = WindowController(window: OrbeWindowFake(), terminals: TabTerminalsFake())
    addTeardownBlock { @MainActor in controller.session.finalizeHarnessForTermination() }
    return (controller, Env(runtime: controller.harnessRuntime))
  }

  func fetch(
    _ url: String, _ env: Env, progress: HarnessPluginProgress? = nil
  ) throws -> HarnessPluginFetch {
    let input = try XCTUnwrap(HarnessPluginRemoteInput(url))
    return try finish(
      env.coordinator.fetch(
        input, mode: .detached, progress: progress ?? HarnessPluginProgress()))
  }

  func registerAll(
    _ remote: HarnessPluginRemoteFixture, _ env: Env, url: String? = nil
  ) throws -> [HarnessRegisteredPlugin] {
    let progress = HarnessPluginProgress()
    let fetched = try fetch(url ?? remote.url, env, progress: progress)
    return try finish(
      env.coordinator.register(
        fetched, plugins: [], autoUpdate: false, mode: .detached, progress: progress)
    ).registered
  }

  func finish<Value>(_ task: Task<Value, Error>) throws -> Value {
    try HarnessEngineTestSupport.awaitMain { try await task.value }
  }

  func packages() -> [String] {
    let inventory = try? HarnessPluginPackageStore.inventory()
    return (inventory?.packages ?? []).map { "\($0.id)/\($0.commit)" }.sorted()
  }

  func stagings() -> [String] {
    (try? HarnessPluginPackageStore.inventory())?.staging ?? []
  }
}
