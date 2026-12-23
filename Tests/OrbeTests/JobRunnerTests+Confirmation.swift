import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 終了と workspace の削除の前に、中断してよいかを確認する実行の数。
extension JobRunnerTests {
  /// 終了で中断される実行だけを、いちばん外側の実行で数える。残る実行まで数えると、待っているだけのジョブで確認が出続ける。
  func testOnlyRunningOutermostRunsAreCountedForConfirmation() throws {
    openRunner()
    let gate = try CommandGate()
    let other = UUID()
    folders[other] = folders[Self.workspace]
    let queue: JobFields = ["concurrency": ["kind": "queue"]]
    try register("child", steps: [Self.shell("a", gate.wait)])
    try register("parent", queue, steps: [Self.subjob("s", "child")])
    try register("child", steps: [Self.shell("a", gate.wait)], in: other)
    XCTAssertEqual(runner.runsToConfirm(in: nil), 0)

    _ = try start("parent")
    let waiting = try start("parent")
    XCTAssertEqual(try stored(waiting).status, .queued)
    _ = try runner.start(JobKey(workspace: other, id: "child"))

    XCTAssertEqual(runner.runsToConfirm(in: nil), 2)
    XCTAssertEqual(runner.runsToConfirm(in: Self.workspace), 1)
  }
}
