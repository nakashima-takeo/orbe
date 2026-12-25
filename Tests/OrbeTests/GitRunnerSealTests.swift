import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class GitRunnerSealTests: OrbeTestCase {
  var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  func testAnEditorIsNeverWaitedFor() throws {
    let fixture = try GitHangFixture()
    defer { fixture.release() }
    let editor = try fixture.installScript("editor.sh", body: fixture.waitingBody)
    XCTAssertTrue(repo.git(["config", "core.editor", editor]).isSuccess)
    try repo.write("a.txt", "changed\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    var output: GitRunner.Output?
    let started = Date()
    GitRunner.shared.run(["commit"], cwd: repo.root, handle: GitRunner.Handle(attended: true)) {
      output = $0
    }
    pumpMain(until: { output != nil }, timeout: 10, "エディタを待たない")
    XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    XCTAssertEqual(output?.isSuccess, false)
  }

  private func fetchRecordingSsh(
    attended: Bool = true, recording names: [String] = ["SSH_ASKPASS_REQUIRE", "SSH_ASKPASS"]
  ) throws -> (env: String, failure: GitWriteFailure?) {
    try recordingSsh(names) { done in
      repo.files().fetch(attended: attended, onProgress: { _ in }, completion: done)
    }
  }

  private func recordingSsh(
    _ names: [String], fetch: (@escaping (GitWriteFailure?) -> Void) throws -> Void
  ) throws -> (env: String, failure: GitWriteFailure?) {
    let record = TestScratch.caseDir.appendingPathComponent("ssh-env").path
    let script = TestScratch.caseDir.appendingPathComponent("record-ssh.sh").path
    let values = names.map { "\"$\($0)\"" }.joined(separator: " ")
    try """
    #!/bin/sh
    printf '%s\\n' \(values) > "\(record)"
    echo 'recorded' >&2
    exit 1
    """.write(toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
    XCTAssertTrue(repo.git(["config", "core.sshCommand", script]).isSuccess)
    XCTAssertTrue(
      repo.git(["remote", "add", "origin", "ssh://git@example.invalid/r.git"]).isSuccess)
    let outcome = WriteOutcome()

    try fetch(outcome.receive)
    pumpMain(until: { outcome.finished }, timeout: 20)
    return (try String(contentsOfFile: record, encoding: .utf8), outcome.failure)
  }

  func testSshIsToldItCannotAsk() throws {
    let fetched = try fetchRecordingSsh()
    XCTAssertEqual(
      fetched.env, "force\n/usr/bin/false\n", "askpass を必ず使い、その askpass はすぐ失敗する")
    guard case .reason = fetched.failure else {
      return XCTFail("分類できない失敗は「その他」: \(String(describing: fetched.failure))")
    }
  }

  func testTheUsersGuiAskpassIsKept() throws {
    TestEnvironment.set(["SSH_ASKPASS": "/opt/gui-askpass"])
    XCTAssertEqual(try fetchRecordingSsh().env, "force\n/opt/gui-askpass\n")
  }

  func testAnUnattendedFetchNeverAsksEvenThroughTheUsersGuiAskpass() throws {
    TestEnvironment.set(["SSH_ASKPASS": "/opt/gui-askpass", "GIT_ASKPASS": "/opt/gui-askpass"])
    let fetched = try fetchRecordingSsh(
      attended: false, recording: ["SSH_ASKPASS", "GIT_ASKPASS", "GCM_INTERACTIVE"])
    XCTAssertEqual(fetched.env, "/usr/bin/false\n/usr/bin/false\nnever\n")
  }

  func testFetchingPullRequestCommitsNeverAsksEvenThroughTheUsersGuiAskpass() throws {
    TestEnvironment.set(["SSH_ASKPASS": "/opt/gui-askpass", "GIT_ASKPASS": "/opt/gui-askpass"])
    let fetched = try recordingSsh(["SSH_ASKPASS", "GIT_ASKPASS", "GCM_INTERACTIVE"]) { done in
      try repo.open().fetch(
        commits: [String(repeating: "1", count: 40)], from: "origin",
        handle: GitRunner.Handle(attended: true), completion: done)
    }
    XCTAssertEqual(fetched.env, "/usr/bin/false\n/usr/bin/false\nnever\n")
  }

  private func failed(stderr: String, stdout: String = "") -> GitRunner.Output {
    GitRunner.Output(
      status: 128, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8), ending: .completed,
      exited: true)
  }

  func testRemoteFailuresAreClassified() {
    XCTAssertEqual(
      GitWriteFailure.ofRemote(
        failed(
          stderr: """
            Load key "/dev/null": invalid format\r
            git@github.com: Permission denied (publickey).\r
            fatal: Could not read from remote repository.

            Please make sure you have the correct access rights
            and the repository exists.

            """)), .authentication)
    XCTAssertEqual(
      GitWriteFailure.ofRemote(
        failed(
          stderr: """
            Host key verification failed.
            fatal: Could not read from remote repository.

            Please make sure you have the correct access rights
            and the repository exists.

            """)), .unknownHostKey)
    XCTAssertEqual(
      GitWriteFailure.ofRemote(
        failed(
          stderr: """
            error: unable to read askpass response from '/usr/bin/false'
            fatal: could not read Username for 'https://github.com': terminal prompts disabled

            """)), .authentication)
    XCTAssertEqual(
      GitWriteFailure.ofRemote(
        failed(stderr: "fatal: 'nowhere' does not appear to be a git repository\n")),
      .reason("fatal: 'nowhere' does not appear to be a git repository"))
    XCTAssertEqual(
      GitWriteFailure.ofRemote(
        GitRunner.Output(
          status: -1, stdout: Data(), stderr: Data(), ending: .cancelled, exited: true)),
      .cancelled)
  }
}
