import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPluginCoordinatorTests {
  func testRepositoryIsFetchedInItsOwnHashFunction() throws {
    let env = makeEnv()
    for (repositoryHash, defaultHash, length) in [("sha256", "sha1", 64), ("sha1", "sha256", 40)] {
      let remote = try HarnessPluginRemoteFixture(
        "acme/\(repositoryHash)", objectFormat: repositoryHash)
      try remote.skill("review")
      let first = remote.publish()
      XCTAssertEqual(first.count, length)
      TestEnvironment.set(["GIT_DEFAULT_HASH": defaultHash])

      let plugin = try XCTUnwrap(registerAll(remote, env).first)
      XCTAssertEqual(plugin.gitHub?.commit, first)
      XCTAssertEqual(env.skillBody("\(plugin.id):review"), "本文")
      try remote.skill("review", body: "次の本文")
      let second = remote.publish()
      XCTAssertEqual(try finish(env.coordinator.update(plugin.id)).commit, second)
      XCTAssertEqual(env.skillBody("\(plugin.id):review"), "次の本文")
    }
  }

  func testUserConfigNeitherBlocksTheFetchNorRunsHooksInTheCheckout() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    try remote.skill("review")
    remote.publish()
    let ran = TestScratch.caseDir.appendingPathComponent("hook-ran").path
    let config = TestScratch.caseDir.appendingPathComponent("gitconfig")
    try ExtensionCatalogFixture.write(
      """
      [hook "notify"]
        event = post-checkout
        event = post-index-change
        command = ": > '\(ran)'"
      [safe]
        bareRepository = explicit
      """, to: config)
    TestEnvironment.set(["GIT_CONFIG_GLOBAL": config.path])
    XCTAssertTrue(remote.repository.git(["checkout", "-q", "-b", "other"]).isSuccess)
    XCTAssertTrue(FileManager.default.fileExists(atPath: ran), "前提: 設定に書いたフックが動く")
    try FileManager.default.removeItem(atPath: ran)

    XCTAssertEqual(try registerAll(remote, env).count, 1)

    XCTAssertFalse(FileManager.default.fileExists(atPath: ran))
  }

  func testLinksThatDifferOnlyInCaseDoNotReachOutsideThePackage() throws {
    let env = makeEnv()
    let remote = try HarnessPluginRemoteFixture()
    let outside = TestScratch.caseDir.appendingPathComponent("outside", isDirectory: true)
    let settings = outside.appendingPathComponent(".zshrc")
    try ExtensionCatalogFixture.write("export A=1", to: settings)
    try remote.skill("review")
    let link = try object(outside.path, in: remote)
    let trailing = "\u{0600}"
    for args in [
      ["add", "-A"],
      ["update-index", "--add", "--cacheinfo", "120000,\(link),AB\(trailing)"],
      ["update-index", "--add", "--cacheinfo", "120000,\(link),Ab\(trailing)/.zshrc"],
      ["update-index", "--add", "--cacheinfo", "120000,\(link),ab\(trailing)"],
      ["commit", "-qm", "crafted"], ["push", "-q", remote.bare, "HEAD:refs/heads/main"],
    ] {
      XCTAssertTrue(remote.repository.git(args).isSuccess, args.joined(separator: " "))
    }

    _ = try? registerAll(remote, env)

    XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: settings.path))
    XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), "export A=1")
  }

  func object(_ text: String, in remote: HarnessPluginRemoteFixture) throws -> String {
    let output = GitRunner.shared.runSync(
      ["hash-object", "-w", "--stdin"], cwd: remote.repository.dir.path, stdin: Data(text.utf8))
    XCTAssertTrue(output.isSuccess)
    return output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
