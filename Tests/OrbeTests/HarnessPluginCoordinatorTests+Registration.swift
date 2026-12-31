import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPluginCoordinatorTests {
  func testPluginIsNamedAfterItsManifestOrFolderWithinTheNamingRules() throws {
    let env = makeEnv()
    let long = String(repeating: "a", count: HarnessIdentifier.maxSegmentBytes + 1)
    let manifests = ["folder": "Review Kit!", "kit": "日本語"]
    let cases = [
      ("first/My Plugin", "my-plugin"), ("second/My Plugin", "my-plugin-2"),
      ("folder", "review-kit"), ("kit", "kit"), ("日本語", "plugin"),
      ("first/\(long)", String(long.dropLast())), ("second/\(long)", "\(long.dropLast(3))-2"),
    ]
    for (path, id) in cases {
      let folder = TestScratch.caseDir.appendingPathComponent(path, isDirectory: true)
      try ExtensionCatalogFixture.skill(in: folder, "review")
      if let manifest = manifests[path] {
        try ExtensionCatalogFixture.write(
          #"{"name":"\#(manifest)"}"#,
          to: folder.appendingPathComponent(".claude-plugin/plugin.json"))
      }
      XCTAssertEqual(try finish(env.coordinator.registerLocal(folder.path)).id, id, path)
    }
  }

  func testFolderWithoutAUsablePluginIsRefusedWithItsReason() throws {
    let env = makeEnv()
    let root = TestScratch.caseDir
    try ExtensionCatalogFixture.write("x", to: root.appendingPathComponent("plain/README.md"))
    try ExtensionCatalogFixture.write(
      #"{"plugins":[]}"#, to: root.appendingPathComponent("market/.cursor-plugin/marketplace.json"))
    try ExtensionCatalogFixture.write(
      "{", to: root.appendingPathComponent("broken/.claude-plugin/plugin.json"))
    func refusal(_ name: String) -> HarnessPluginError? {
      do {
        _ = try finish(env.coordinator.registerLocal(root.appendingPathComponent(name).path))
        return nil
      } catch {
        return error as? HarnessPluginError
      }
    }

    XCTAssertEqual(refusal("plain"), .noPlugin)
    XCTAssertEqual(refusal("market"), .marketplaceFolder)
    for name in ["broken", "missing"] {
      guard case .invalidPlugin = refusal(name) else {
        XCTFail("\(name) は、読めない理由を添えて拒否する")
        continue
      }
    }
    XCTAssertEqual(env.configStore.registeredPlugins, [])
  }

  func testRegistrationFollowsTheBranchTagOrCommitOfItsURL() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.skill("review", body: "最初の本文", in: "plugins/fiori")
    let first = remote.publish("release/1.0")
    remote.tag("v1")
    remote.tag("release/1.0")
    remote.acceptWebURLs()
    let web = "https://github.com/acme/kit/tree"
    let refs: [HarnessPluginRef] = [
      .name("refs/heads/release/1.0"), .name("refs/tags/v1"), .commit(first),
    ]
    let qualified = try fetch("\(web)/refs/heads/release/1.0/plugins/fiori", env)
    XCTAssertEqual(qualified.location.ref, refs[0])
    XCTAssertEqual(qualified.location.subpath, "plugins/fiori")
    env.coordinator.discard(qualified)

    let registered = try ["release/1.0", "v1", first].flatMap {
      try registerAll(remote, env, url: "\(web)/\($0)/plugins/fiori")
    }
    XCTAssertEqual(registered.map(\.id), ["fiori", "fiori-2", "fiori-3"])
    XCTAssertEqual(registered.map(\.gitHub?.ref), refs)
    XCTAssertEqual(registered.map(\.gitHub?.subpath), Array(repeating: "plugins/fiori", count: 3))
    XCTAssertEqual(registered.map(\.gitHub?.commit), Array(repeating: first, count: 3))

    try remote.skill("review", body: "次の本文", in: "plugins/fiori")
    let second = remote.publish("release/1.0")
    let updated = try registered.map {
      try finish(env.coordinator.update($0.id)).commit
    }
    XCTAssertEqual(updated, [second, first, first], "ブランチだけが新しいコミットへ進む")
    XCTAssertEqual(env.skillBody("fiori:review"), "次の本文")

    XCTAssertThrowsError(try registerAll(remote, env, url: "\(web)/release/1.0/plugins/fiori")) {
      XCTAssertEqual($0 as? HarnessPluginError, .alreadyRegistered("fiori"))
    }
    XCTAssertThrowsError(try registerAll(remote, env, url: "\(web)/gone/plugins/fiori")) {
      XCTAssertEqual($0 as? HarnessPluginError, .refNotFound("gone/plugins/fiori"))
    }
    let connections = remote.connections
    XCTAssertThrowsError(try registerAll(remote, env, url: "\(web)/a%20b")) {
      XCTAssertEqual($0 as? HarnessPluginError, .refNotFound("a b"))
    }
    XCTAssertEqual(remote.connections, connections, "git の名前にできない ref は問い合わせない")
  }

  func testRepositoryWhoseItemsAreAllElsewhereIsRegisteredAsOnePlugin() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.manifest("kit")
    try remote.skill("review")
    try remote.marketplace(
      #"{"name":"acme","plugins":[{"name":"kit","source":{"source":"github","repo":"acme/kit"}}]}"#)
    remote.publish()

    let fetched = try fetch(remote.url, env)
    XCTAssertNil(env.coordinator.selectionRequired(for: fetched))
    XCTAssertThrowsError(try register(fetched, ["kit"], env)) {
      XCTAssertEqual($0 as? HarnessPluginError, .singlePlugin)
    }
    let plugin = try XCTUnwrap(registerAll(remote, env).first)
    XCTAssertEqual(plugin.id, "kit")
    XCTAssertNil(plugin.gitHub?.marketplacePlugin)
    XCTAssertEqual(env.skillBody("kit:review"), "本文")
  }

  func testCancellingKeepsAndReportsTheItemsAlreadyRegistered() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    for name in ["sales", "legal"] { try remote.skill("draft", in: name) }
    try remote.marketplace(
      """
      {"name":"acme","plugins":[
        {"name":"sales","source":"./sales"},{"name":"legal","source":"./legal"}
      ]}
      """)
    remote.publish()
    let fetched = try fetch(remote.url, env)
    let registering = env.coordinator.register(
      fetched, plugins: ["sales", "legal"], autoUpdate: false, mode: .detached,
      progress: HarnessPluginProgress())
    let observer = env.configStore.addChangeObserver { _ in registering.cancel() }
    defer { env.configStore.removeChangeObserver(observer) }

    let report = try finish(registering)

    XCTAssertEqual(report.registered.map(\.id), ["sales"])
    XCTAssertEqual(report.failed, [])
    XCTAssertEqual(env.configStore.registeredPlugins.map(\.id), ["sales"])
  }

  private func register(
    _ fetched: HarnessPluginFetch, _ plugins: [String], _ env: Env
  ) throws -> HarnessPluginRegistrationReport {
    try finish(
      env.coordinator.register(
        fetched, plugins: plugins, autoUpdate: false, mode: .detached,
        progress: HarnessPluginProgress()))
  }

  func testRepositoryThatCannotBeRegisteredLeavesOnlyItsReason() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    func refusal() -> HarnessPluginError? {
      do {
        _ = try registerAll(remote, env)
        return nil
      } catch {
        return error as? HarnessPluginError
      }
    }

    XCTAssertEqual(refusal(), .noPlugin, "コミットの無いリポジトリ")
    try remote.repository.write("README.md", "x")
    remote.publish()
    XCTAssertEqual(refusal(), .noPlugin)
    try remote.marketplace("{")
    remote.publish()
    XCTAssertEqual(refusal(), .invalidMarketplace(".claude-plugin/marketplace.json"))

    let messages: [(String, HarnessPluginError)] = [
      (
        "ERROR: Repository not found.\nfatal: Could not read from remote repository.",
        .repositoryNotAccessible
      ),
      (
        "fatal: repository 'https://git.example.com/acme/kit.git/' not found",
        .repositoryNotAccessible
      ),
      ("git@github.com: Permission denied (publickey).", .repositoryNotAccessible),
      ("Host key verification failed.", .unknownHostKey),
    ]
    for (message, error) in messages {
      try remote.refuseConnections(message)
      XCTAssertEqual(refusal(), error, message)
    }
    try remote.refuseConnections("ssh: Could not resolve hostname github.com")
    guard case .git = refusal() else { return XCTFail("分類できない失敗は、git の理由を示す") }

    XCTAssertEqual(env.configStore.registeredPlugins, [])
    pumpMain(until: { !env.coordinator.hasPendingWork }, "回収の終わり")
    XCTAssertEqual(stagings(), [])
    XCTAssertEqual(packages(), [])
  }
}
