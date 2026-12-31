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
  private let refusal: URL
  private let log: URL

  init(_ path: String = "acme/kit", objectFormat: String = "sha1") throws {
    repository = try TempGitRepo(name: "plugin-source")
    url = "ssh://git@github.com/\(path).git"
    remotes = TestScratch.caseDir.appendingPathComponent("remotes", isDirectory: true)
    bare = remotes.appendingPathComponent("\(path).git").path
    gate = remotes.appendingPathComponent("closed")
    refusal = remotes.appendingPathComponent("refusal")
    log = remotes.appendingPathComponent("ssh.log")
    try FileManager.default.createDirectory(at: remotes, withIntermediateDirectories: true)
    try FileManager.default.removeItem(at: repository.dir.appendingPathComponent(".git"))
    let initialize = ["init", "-q", "-b", "main", "--object-format=\(objectFormat)"]
    for args in [
      initialize, ["config", "user.email", "t@example.com"], ["config", "user.name", "t"],
      initialize + ["--bare", bare],
      ["-C", bare, "config", "uploadpack.allowFilter", "true"],
      ["-C", bare, "config", "uploadpack.allowAnySHA1InWant", "true"],
    ] {
      XCTAssertTrue(repository.git(args).isSuccess, args.joined(separator: " "))
    }
    let ssh = remotes.appendingPathComponent("ssh")
    try ExtensionCatalogFixture.executable(
      at: ssh,
      """
      echo "$SSH_ASKPASS $@" >> "\(log.path)"
      if [ -e "\(refusal.path)" ]; then cat "\(refusal.path)" >&2; exit 255; fi
      waited=0
      while [ -e "\(gate.path)" ] && [ "$waited" -lt 600 ]; do sleep 0.05; waited=$((waited+1)); done
      for last; do :; done
      exec sh -c "$(printf '%s' "$last" | sed "s#'/#'\(remotes.path)/#")"
      """)
    TestEnvironment.set(["GIT_SSH_COMMAND": ssh.path, "GIT_SSH_VARIANT": "ssh"])
    try repository.write(".gitignore", "")
    try FileManager.default.removeItem(at: repository.dir.appendingPathComponent("a.txt"))
  }

  var connections: Int { askpasses.count }

  var askpasses: [String] {
    let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").map { String($0.prefix { $0 != " " }) }
  }

  func refuseConnections(_ message: String) throws {
    try Data("\(message)\n".utf8).write(to: refusal)
  }

  func acceptConnections() throws {
    try FileManager.default.removeItem(at: refusal)
  }

  func acceptWebURLs() {
    configureGit(["url.ssh://git@github.com/.insteadOf": "https://github.com/"])
  }

  func configureGit(_ settings: KeyValuePairs<String, String>) {
    var environment = ["GIT_CONFIG_COUNT": "\(settings.count)"]
    for (index, setting) in settings.enumerated() {
      environment["GIT_CONFIG_KEY_\(index)"] = setting.key
      environment["GIT_CONFIG_VALUE_\(index)"] = setting.value
    }
    TestEnvironment.set(environment)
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

  func tag(_ name: String) {
    for args in [["tag", "-am", name, name], ["push", "-q", bare, "refs/tags/\(name)"]] {
      XCTAssertTrue(repository.git(args).isSuccess, args.joined(separator: " "))
    }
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
