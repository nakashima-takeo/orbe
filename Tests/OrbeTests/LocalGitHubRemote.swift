import Foundation
import XCTest

@testable import Orbe

struct LocalGitHubRemote {
  private let sshLog: String

  init(
    _ repository: String, branches: [String] = [], in repo: String,
    scratch: String
  ) throws {
    let bare = (scratch as NSString).appendingPathComponent("origin-github.git")
    let ssh = (scratch as NSString).appendingPathComponent("origin-ssh")
    sshLog = ssh + ".log"
    let git = { (args: [String], cwd: String) in
      XCTAssertTrue(GitRunner.shared.runSync(args, cwd: cwd).isSuccess, args.joined(separator: " "))
    }
    git(["init", "-q", "--bare", "-b", "main", bare], scratch)
    git(["push", "-q", bare, "main"], repo)
    for branch in branches {
      git(["branch", branch, "main"], bare)
    }
    try """
    #!/bin/sh
    echo "$@" >> "\(sshLog)"
    for last; do :; done
    exec sh -c "$(printf '%s' "$last" | sed "s#'/\(repository).git'#'\(bare)'#")"
    """.write(toFile: ssh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh)
    git(["remote", "add", "origin", "ssh://git@github.com/\(repository).git"], repo)
    git(["config", "core.sshCommand", ssh], repo)
    git(["config", "ssh.variant", "simple"], repo)
  }

  var wasFetched: Bool { fetchCount > 0 }

  var fetchCount: Int {
    let log = (try? String(contentsOfFile: sshLog, encoding: .utf8)) ?? ""
    return log.split(separator: "\n").filter { $0.contains("github.com") }.count
  }
}
