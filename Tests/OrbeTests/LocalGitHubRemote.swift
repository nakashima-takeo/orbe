import Foundation
import XCTest

@testable import Orbe

/// github.com の URL（`ssh://git@github.com/<repository>.git`）の remote を、ローカルの bare リポジトリで立てる。
/// ssh は起こさない: リポジトリの `core.sshCommand` を、git が渡す upload-pack のコマンドを bare リポジトリに向けて走らせる
/// スクリプトにする（`ssh.variant=simple` で ssh の選択肢を付けさせない）。台帳は insteadOf を展開した後の URL を読むので、
/// insteadOf ではローカルへ向けられない。
struct LocalGitHubRemote {
  /// ssh の代役が受けた呼び出しの記録。
  private let sshLog: String

  /// `repo` に remote `name` を足す。bare リポジトリと ssh の代役は `scratch` に置く。`repo` の main を送り、
  /// `branches` を main から切る。
  init(
    _ repository: String, as name: String = "origin", branches: [String] = [], in repo: String,
    scratch: String
  ) throws {
    let bare = (scratch as NSString).appendingPathComponent("\(name)-github.git")
    let ssh = (scratch as NSString).appendingPathComponent("\(name)-ssh")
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
    git(["remote", "add", name, "ssh://git@github.com/\(repository).git"], repo)
    git(["config", "core.sshCommand", ssh], repo)
    git(["config", "ssh.variant", "simple"], repo)
  }

  /// fetch がネットワークに出ず、ssh の代役を通った。
  var wasFetched: Bool {
    (try? String(contentsOfFile: sshLog, encoding: .utf8))?.contains("github.com") == true
  }
}
