import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SessionControllerStartSourcesTests {
  func testARepositoryThatCannotBeReadIsAnErrorInsteadOfAnEmptyList() throws {
    try FixtureGit(directory: repo.dir).makeUnreadable()
    for refresh in [true, false] {
      XCTAssertThrowsError(try sources(refresh: refresh), "refresh: \(refresh)") {
        let error = $0 as? ControlError
        let message = error?.message ?? "\($0)"
        XCTAssertEqual(error?.code, -32000)
        XCTAssertTrue(message.hasPrefix("cannot check the git repository: "), message)
        XCTAssertTrue(message.contains("fatal: invalid gitfile format: "), message)
      }
    }
    XCTAssertEqual(gitHub.asked, 0)
  }

  func testTheListIsAnErrorWhenGitDoesNotAnswerInTenSeconds() throws {
    let fifo = TestScratch.caseDir.appendingPathComponent("config.fifo").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)
    repo.git(["config", "include.path", fifo])
    var writer: Int32 = -1
    defer { if writer >= 0 { close(writer) } }
    var result: Result<StartSources, any Error>?
    Task {
      do {
        result = .success(
          try await self.session.controlStartSources(.init(workspaceId: self.ids.main)))
      } catch { result = .failure(error) }
    }
    pumpMain(
      until: {
        writer = open(fifo, O_WRONLY | O_NONBLOCK)
        return writer >= 0
      }, "git が設定の読み込みで止まらない")
    clock.advance(by: 9)
    nextTurn()
    XCTAssertNil(result)
    clock.advance(by: 1)
    pumpMain(until: { result != nil }, "10 秒で返らない")
    XCTAssertThrowsError(try result?.get()) {
      let error = $0 as? ControlError
      XCTAssertEqual(error?.code, -32000)
      XCTAssertEqual(
        error?.message, "cannot check the git repository: git did not respond")
    }
  }

  func testAConversationDoesNotStartInARepositoryThatCannotBeRead() throws {
    let git = FixtureGit(directory: repo.dir)
    try git.makeUnreadable()
    let reply = try startConversation(from: "remote:origin/feat")
    try git.makeReadable()
    XCTAssertEqual(reply.outcome, .failed)
    XCTAssertEqual(
      reply.message?.contains("fatal: invalid gitfile format: "), true, reply.message ?? "")
    assertNothingWasMade("feat")
  }
}
