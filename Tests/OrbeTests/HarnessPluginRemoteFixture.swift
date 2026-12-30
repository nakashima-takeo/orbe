import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessPluginRemoteFixture {
  let repository: TempGitRepo
  let url: String
  private let remotes: URL
  let bare: String
  private let gate: URL
  private let log: URL

  init(_ path: String = "acme/kit") throws {
    repository = try TempGitRepo(name: "plugin-source")
    url = "ssh://git@github.com/\(path).git"
    remotes = TestScratch.caseDir.appendingPathComponent("remotes", isDirectory: true)
    bare = remotes.appendingPathComponent("\(path).git").path
    gate = remotes.appendingPathComponent("closed")
    log = remotes.appendingPathComponent("ssh.log")
    try FileManager.default.createDirectory(at: remotes, withIntermediateDirectories: true)
    for args in [
      ["init", "-q", "--bare", "-b", "main", bare],
      ["-C", bare, "config", "uploadpack.allowFilter", "true"],
      ["-C", bare, "config", "uploadpack.allowAnySHA1InWant", "true"],
    ] {
      XCTAssertTrue(repository.git(args).isSuccess, args.joined(separator: " "))
    }
    let ssh = remotes.appendingPathComponent("ssh")
    try ExtensionCatalogFixture.executable(
      at: ssh,
      """
      echo "$@" >> "\(log.path)"
      waited=0
      while [ -e "\(gate.path)" ] && [ "$waited" -lt 600 ]; do sleep 0.05; waited=$((waited+1)); done
      for last; do :; done
      exec sh -c "$(printf '%s' "$last" | sed "s#'/#'\(remotes.path)/#")"
      """)
    TestEnvironment.set(["GIT_SSH_COMMAND": ssh.path, "GIT_SSH_VARIANT": "ssh"])
    try repository.write(".gitignore", "")
    try FileManager.default.removeItem(at: repository.dir.appendingPathComponent("a.txt"))
  }

  var connections: Int {
    let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").count
  }

  func holdConnections() throws {
    try Data().write(to: gate)
  }

  func releaseConnections() throws {
    try FileManager.default.removeItem(at: gate)
  }

  func skill(_ name: String, body: String = "本文", in folder: String = "") throws {
    try ExtensionCatalogFixture.skill(
      in: repository.dir.appendingPathComponent(folder, isDirectory: true), name, body: body)
  }

  func manifest(_ name: String, in folder: String = "") throws {
    try repository.write(
      (folder.isEmpty ? "" : "\(folder)/") + ".claude-plugin/plugin.json", #"{"name":"\#(name)"}"#)
  }

  func marketplace(_ json: String) throws {
    try repository.write(".claude-plugin/marketplace.json", json)
  }

  @discardableResult
  func publish(_ branch: String = "main") -> String {
    for args in [
      ["add", "-A"], ["commit", "-qm", "publish"],
      ["push", "-q", bare, "HEAD:refs/heads/\(branch)"],
    ] {
      XCTAssertTrue(repository.git(args).isSuccess, args.joined(separator: " "))
    }
    return repository.head()
  }
}
