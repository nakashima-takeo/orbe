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
    let unchanged = try finish(env.coordinator.update("review-kit", origin: .controlAPI))
    XCTAssertEqual(unchanged, HarnessPluginUpdateResult(previousCommit: first, commit: first))

    try remote.skill("review", body: "次の本文")
    let second = remote.publish()
    let updated = try finish(env.coordinator.update("review-kit", origin: .controlAPI))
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
    try remote.marketplace(
      """
      {"name":"acme","metadata":{"pluginRoot":"./plugins"},"plugins":[
        {"name":"sales","source":"./plugins/sales"},
        {"name":"legal","source":"legal"},
        {"name":"outside","source":"../outside"},
        {"name":"missing","source":"./plugins/missing"},
        {"name":"elsewhere","source":{"source":"github","repo":"acme/other"}}
      ]}
      """)
    remote.publish("release/next")
    let input = try XCTUnwrap(
      HarnessPluginRemoteInput("https://github.com/acme/kit/tree/release/next"))
    let overSSH = try XCTUnwrap(HarnessPluginRemote(url: remote.url))
    XCTAssertTrue(input.remote.isSameRepository(as: overSSH))
    TestEnvironment.set([
      "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "url.ssh://git@github.com/.insteadOf",
      "GIT_CONFIG_VALUE_0": "https://github.com/",
    ])

    let fetched = try finish(
      env.coordinator.fetch(input, origin: .controlAPI, progress: HarnessPluginProgress()))
    XCTAssertEqual(fetched.location.ref, .name("refs/heads/release/next"))
    let choices = try XCTUnwrap(env.coordinator.selectionRequired(for: fetched))
    XCTAssertEqual(choices.map(\.name), ["sales", "legal", "outside", "missing", "elsewhere"])
    XCTAssertEqual(
      choices.map(\.obstacle),
      [nil, nil, .folderMissing, .folderMissing, .otherSource("acme/other")])
    let report = try finish(
      env.coordinator.register(
        fetched, plugins: ["sales", "legal", "missing"], autoUpdate: false,
        progress: HarnessPluginProgress()))

    XCTAssertEqual(report.registered.map(\.id), ["sales", "legal"])
    XCTAssertEqual(
      report.failed,
      [.init(name: "missing", error: .itemUnavailable("missing", .folderMissing))])
    XCTAssertEqual(env.skillBody("sales:draft"), "sales")
    XCTAssertEqual(env.skillBody("legal:draft"), "legal")
    pumpMain(until: { self.stagings().isEmpty }, "作業場所の回収")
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

    let registered = try registerAll(remote, env)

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

  func testUnregisteringDuringAnUpdateDiscardsTheUpdate() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.skill("review")
    remote.publish()
    let registered = try registerAll(remote, env)
    let id = try XCTUnwrap(registered.first?.id)
    try remote.skill("review", body: "次の本文")
    remote.publish()

    try remote.holdConnections()
    let connections = remote.connections
    let update = try env.coordinator.update(id, origin: .controlAPI)
    pumpMain(until: { remote.connections > connections }, "更新の開始")
    try env.coordinator.unregister(id)
    try remote.releaseConnections()

    XCTAssertThrowsError(try finish(update)) {
      XCTAssertEqual($0 as? HarnessPluginError, .cancelled)
    }
    XCTAssertEqual(env.configStore.registeredPlugins, [])
    pumpMain(until: { self.packages().isEmpty && self.stagings().isEmpty }, "版の回収")
  }

  func testPackageInUseIsKeptUntilItsLastUserGoesAway() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    let first = remote.publish()
    _ = try registerAll(remote, env)
    var provider: HarnessLiveContextProvider? = env.makeProvider()
    guard case .available(let skill) = provider?.resolveSkill(name: "kit:review") else {
      return XCTFail("前提: スキルの場所を渡す")
    }
    try remote.skill("review", body: "次の本文")
    let second = remote.publish()

    _ = try finish(env.coordinator.update("kit", origin: .controlAPI))
    pumpMain(until: { !env.coordinator.hasPendingWork }, "回収の終わり")
    XCTAssertEqual(packages(), ["kit/\(first)", "kit/\(second)"].sorted())
    XCTAssertTrue(FileManager.default.fileExists(atPath: skill.directory))

    provider = nil
    pumpMain(until: { self.packages() == ["kit/\(second)"] }, "使い終わった版の回収")
  }

  func testFoldersWithoutARegistrationAreCollected() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    let commit = remote.publish()
    _ = try registerAll(remote, env)
    let root = try XCTUnwrap(HarnessPluginPackage.root)
    let unused = String(repeating: "a", count: 40)
    for path in [
      "kit/\(unused)/plugin", "gone/\(commit)/plugin", ".staging/interrupted/repo",
      ".staging/trash-old/plugin",
    ] {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(path), withIntermediateDirectories: true)
    }

    env.coordinator.collectUnused()

    pumpMain(until: { !env.coordinator.hasPendingWork }, "回収の終わり")
    XCTAssertEqual(packages(), ["kit/\(commit)"])
    XCTAssertEqual(stagings(), [])
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("gone").path))
  }

  func testLocalFolderIsReadInPlaceAndKeptWhenUnregistered() throws {
    let env = makeEnv()
    let folder = TestScratch.caseDir.appendingPathComponent("My Plugin", isDirectory: true)
    try ExtensionCatalogFixture.skill(in: folder, "review", body: "最初の本文")

    let plugin = try finish(env.coordinator.registerLocal(folder.path))
    XCTAssertEqual(plugin.id, "my-plugin")
    try ExtensionCatalogFixture.skill(in: folder, "review", body: "編集後の本文")
    XCTAssertEqual(env.skillBody("my-plugin:review"), "編集後の本文")

    let alias = TestScratch.caseDir.appendingPathComponent("alias")
    try ExtensionCatalogFixture.symlink(alias, to: folder)
    XCTAssertThrowsError(try finish(env.coordinator.registerLocal(alias.path))) {
      XCTAssertEqual($0 as? HarnessPluginError, .alreadyRegistered("my-plugin"))
    }
    try env.coordinator.unregister("my-plugin")
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
  }

  func testAutomaticCheckUpdatesOnlyPluginsThatOptedIn() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    for name in ["sales", "legal"] { try remote.skill("draft", body: "最初", in: name) }
    try remote.marketplace(
      """
      {"name":"acme","plugins":[
        {"name":"sales","source":"./sales"},{"name":"legal","source":"./legal"}
      ]}
      """)
    remote.publish()
    XCTAssertEqual(try registerAll(remote, env).map(\.id), ["sales", "legal"])
    try env.coordinator.setAutoUpdate("sales", true)
    for name in ["sales", "legal"] { try remote.skill("draft", body: "次", in: name) }
    let next = remote.publish()

    HarnessEngineTestSupport.awaitMainVoid { await env.coordinator.updateAutomatically() }

    XCTAssertEqual(env.skillBody("sales:draft"), "次")
    XCTAssertEqual(env.skillBody("legal:draft"), "最初")
    XCTAssertEqual(env.coordinator.lastChecks.keys.sorted(), ["sales"])
    XCTAssertNil(env.coordinator.lastChecks["sales"]?.error)

    try remote.marketplace(#"{"name":"acme","plugins":[]}"#)
    remote.publish()
    HarnessEngineTestSupport.awaitMainVoid { await env.coordinator.updateAutomatically() }

    XCTAssertEqual(env.coordinator.lastChecks["sales"]?.error, .itemNotFound("sales"))
    XCTAssertEqual(env.configStore.registeredPlugin("sales")?.gitHub?.commit, next)
    XCTAssertEqual(env.skillBody("sales:draft"), "次")
  }

  func testManualUpdateReplacesTheAutomaticUpdateInProgress() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    let first = remote.publish()
    _ = try registerAll(remote, env)
    try env.coordinator.setAutoUpdate("kit", true)
    try remote.skill("review", body: "次の本文")
    let second = remote.publish()

    try remote.holdConnections()
    let connections = remote.connections
    let automatic = Task { await env.coordinator.updateAutomatically() }
    pumpMain(until: { remote.connections > connections }, "自動更新の開始")
    let manual = try env.coordinator.update("kit", origin: .controlAPI)
    HarnessEngineTestSupport.awaitMainVoid { await automatic.value }
    try remote.releaseConnections()

    XCTAssertEqual(
      try finish(manual), HarnessPluginUpdateResult(previousCommit: first, commit: second))
    XCTAssertEqual(env.skillBody("kit:review"), "次の本文")
  }

  func testMaintenanceRepeatsUntilTermination() throws {
    let env = makeEnv()
    let intervals = LockedBox<[TimeInterval]>([])
    let gate = AsyncGate()
    env.coordinator.sleepBeforeNextCheck = { interval in
      let isFirst = intervals.mutate {
        $0.append(interval)
        return $0.count == 1
      }
      if !isFirst { _ = await gate.wait() }
      try Task.checkCancellation()
    }

    env.coordinator.startMaintenance(updatesAutomatically: true)
    pumpMain(until: { intervals.get().count == 2 }, "2 回目の確認の終わり")

    HarnessEngineTestSupport.awaitMainVoid { await env.coordinator.cancelAllAndWait() }
    XCTAssertEqual(intervals.get(), [3600, 3600])
    XCTAssertFalse(env.coordinator.hasPendingWork)
  }

  @MainActor
  struct Env {
    let configStore: HarnessConfigStore
    let coordinator: HarnessPluginCoordinator
    let userRoot: URL

    func makeProvider() -> HarnessLiveContextProvider {
      HarnessLiveContextProvider(
        tabCwd: nil, workspaceRootPath: userRoot.path, workspaceId: UUID(),
        configStore: configStore, pluginPackageUsage: coordinator.packageUsage,
        userRoot: { userRoot })
    }

    func skillBody(_ name: String) -> String? {
      guard case .available(let skill) = makeProvider().resolveSkill(name: name) else { return nil }
      return skill.body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  private func makeEnv() -> Env {
    let configStore = HarnessConfigStore.open()
    addTeardownBlock { @MainActor in configStore.close() }
    let coordinator = HarnessPluginCoordinator(
      configStore: configStore, packageUsage: HarnessPluginPackageUsage(),
      hasUsableDatabases: { configStore.isAvailable })
    return Env(
      configStore: configStore, coordinator: coordinator,
      userRoot: TestScratch.caseDir.appendingPathComponent("home", isDirectory: true))
  }

  private func registerAll(
    _ remote: HarnessPluginRemoteFixture, _ env: Env
  ) throws -> [HarnessRegisteredPlugin] {
    let input = try XCTUnwrap(HarnessPluginRemoteInput(remote.url))
    let progress = HarnessPluginProgress()
    let fetched = try finish(
      env.coordinator.fetch(input, origin: .controlAPI, progress: progress))
    return try finish(
      env.coordinator.register(fetched, plugins: [], autoUpdate: false, progress: progress)
    ).registered
  }

  private func finish<Value>(_ task: Task<Value, Error>) throws -> Value {
    try HarnessEngineTestSupport.awaitMain { try await task.value }
  }

  private func packages() -> [String] {
    let inventory = try? HarnessPluginPackageStore.inventory()
    return (inventory?.packages ?? []).map { "\($0.id)/\($0.commit)" }.sorted()
  }

  private func stagings() -> [String] {
    (try? HarnessPluginPackageStore.inventory())?.staging ?? []
  }

  private func object(_ text: String, in remote: HarnessPluginRemoteFixture) throws -> String {
    let output = GitRunner.shared.runSync(
      ["hash-object", "-w", "--stdin"], cwd: remote.repository.dir.path, stdin: Data(text.utf8))
    XCTAssertTrue(output.isSuccess)
    return output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
