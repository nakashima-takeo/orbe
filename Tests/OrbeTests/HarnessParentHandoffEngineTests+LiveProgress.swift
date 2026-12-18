import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 親ハンドオフの進行中を、連続稼働・ライブ進捗・タブの状態投影・ライブキャップへ「接続中」として一貫して投影し、
/// 確定・失敗・中断で解除することを、実 `HarnessHub` + `HarnessTabBody` + `HarnessStreamModel` 結合で守る。
///
/// 壊れると何が起きるか: 切替中のライブキャップが経過秒なしの「接続中」になる、切替後も経過秒や `working` が残る、
/// 切替中に開始時刻が巻き戻って経過秒が跳ぶ。
extension HarnessParentHandoffEngineTests {
  private struct LiveSurface {
    let hub: HarnessHub
    let body: HarnessTabBody
    let stream: HarnessStreamModel
  }

  /// 静止した親の切替開始で連続稼働を始め、接続中フェーズと開始時刻をライブキャップへ投影し、
  /// 切替中の再導出では開始時刻を据え置き、中断で `idle` と非表示へ戻す。
  func testInFlightHandoffProjectsConnectingLiveActivityUntilInterrupted() throws {
    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--no-connect"]])
    let surface = try makeLiveSurface(launcher: launcher)
    defer { closeLiveSurface(surface) }
    let (hub, body, stream) = (surface.hub, surface.body, surface.stream)
    let startedAt = Date(timeIntervalSince1970: 1_000)
    var clock = startedAt
    hub.now = { clock }
    assertQuiescent(surface, "切替前")

    var result: HarnessParentHandoffResult?
    Task { @MainActor in result = await hub.handoffRoot(to: .codex) }
    pumpMain(until: { hub.isParentHandoffInProgress }, timeout: Support.timeout, "切替の開始")

    XCTAssertTrue(hub.rootSession.hasContinuousActivity)
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(
        sessionId: "s1", phase: .connecting, tool: nil, turnStartedAt: startedAt))
    XCTAssertEqual(body.projectedStatus?.state, "working")
    XCTAssertEqual(
      stream.liveActivity.mode,
      .active(phase: .connecting, tool: nil, thoughtExcerpt: nil, startedAt: startedAt))

    clock = startedAt.addingTimeInterval(5)
    hub.submitHuman("!say 待機した入力")
    hub.notify(.sessionsChanged)
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1")?.turnStartedAt, startedAt, "切替中の再導出で開始時刻を据え置く")

    hub.interrupt()
    pumpMain(until: { result != nil }, timeout: Support.timeout, "切替の中断")
    XCTAssertEqual(result, .rejected("親 CLI の切り替えを中断しました。"))
    assertQuiescent(surface, "中断後")
  }

  /// 確定・起動失敗のどちらで終わっても、開始時に投影した接続中と開始時刻を残さず解除する。
  func testHandoffSettlementClearsConnectingLiveProgress() throws {
    let cases: [(args: [String], expectSwitched: Bool)] = [
      ([], true), (["--exit-code", "3"], false),
    ]
    for (args, expectSwitched) in cases {
      let launcher = Support.fakeLauncher(argsByKind: [.codex: args])
      let surface = try makeLiveSurface(launcher: launcher)
      defer { closeLiveSurface(surface) }
      let hub = surface.hub
      let startedAt = Date(timeIntervalSince1970: 2_000)
      hub.now = { startedAt }

      var inFlightProgress: HarnessSessionLiveProgress?
      var inFlightContinuous = false
      let observer = hub.addObserver { [weak hub] event in
        guard case .sessionsChanged = event, let hub, inFlightProgress == nil,
          hub.isParentHandoffInProgress
        else { return }
        inFlightProgress = hub.liveProgress(forSession: "s1")
        inFlightContinuous = hub.rootSession.hasContinuousActivity
      }
      defer { hub.removeObserver(observer) }

      let result = try Support.awaitMain { await hub.handoffRoot(to: .codex) }
      if case .switched = result {
        XCTAssertTrue(expectSwitched, "\(args)")
      } else {
        XCTAssertFalse(expectSwitched, "\(args): \(result)")
      }
      XCTAssertTrue(inFlightContinuous, "\(args)")
      XCTAssertEqual(
        inFlightProgress,
        HarnessSessionLiveProgress(
          sessionId: "s1", phase: .connecting, tool: nil, turnStartedAt: startedAt),
        "\(args)")
      assertQuiescent(surface, "\(args) の終了後")
    }
  }

  private func makeLiveSurface(launcher: @escaping HarnessAdapterLauncher) throws -> LiveSurface {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, launcher: launcher))
    }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(), binding: .fresh())
    let stream = HarnessStreamModel(body: body)
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.attachHub(hub)
    return LiveSurface(hub: hub, body: body, stream: stream)
  }

  private func closeLiveSurface(_ surface: LiveSurface) {
    surface.body.detachForClose()
    Support.shutdown(surface.hub)
  }

  private func assertQuiescent(
    _ surface: LiveSurface, _ label: String, line: UInt = #line
  ) {
    XCTAssertFalse(surface.hub.rootSession.hasContinuousActivity, label, line: line)
    let progress = surface.hub.liveProgress(forSession: "s1")
    XCTAssertNotEqual(progress?.phase, .connecting, label, line: line)
    XCTAssertNil(progress?.turnStartedAt, label, line: line)
    XCTAssertEqual(surface.body.projectedStatus?.state, "idle", label, line: line)
    XCTAssertEqual(surface.stream.liveActivity.mode, .hidden, label, line: line)
  }
}
