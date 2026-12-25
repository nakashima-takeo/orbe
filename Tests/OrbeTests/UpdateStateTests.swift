import Foundation
import XCTest

@testable import Orbe

final class UpdateStateTests: OrbeTestCase {

  private func makeState() -> UpdateState { UpdateState(currentVersion: "0.1.0") }

  private func ready(_ version: String = "0.2.0") -> UpdateState.ReadyInfo {
    UpdateState.ReadyInfo(version: version, notes: "### 新機能\n- テスト", date: Date(), size: 13_000_000)
  }

  func testCheckingToDownloadingToReady() {
    let state = makeState()
    XCTAssertEqual(state.phase, .idle)

    state.beginCheck()
    XCTAssertEqual(state.phase, .checking)

    state.beginDownload()
    state.setExpectedLength(13_000_000)
    state.receiveData(length: 8_300_000)
    XCTAssertEqual(state.phase, .downloading(received: 8_300_000, total: 13_000_000))

    state.markReady(ready())
    XCTAssertEqual(state.phase, .readyToRestart)
    XCTAssertEqual(state.ready?.version, "0.2.0")
    XCTAssertNotNil(state.lastCheck)
  }

  func testDownloadProgressClampsToTotal() {
    let state = makeState()
    state.beginDownload()
    state.setExpectedLength(100)
    state.receiveData(length: 250)
    XCTAssertEqual(state.phase, .downloading(received: 100, total: 100))
  }

  func testToastPersistsUntilExplicitDismiss() {
    let state = makeState()
    state.markReady(ready())
    XCTAssertTrue(state.toastVisible)

    state.beginCheck()
    state.settleTransientPhase()
    XCTAssertTrue(state.toastVisible, "状態イベントではトーストを下ろさない（自動消滅は存在しない）")

    state.dismissToast()
    XCTAssertFalse(state.toastVisible, "明示的な dismiss だけが下ろす")
  }

  func testToastShowsOncePerVersion() {
    let state = makeState()
    XCTAssertFalse(state.toastVisible)

    state.markReady(ready("0.2.0"))
    XCTAssertTrue(state.toastVisible, "readyToRestart 遷移でトーストが立つ")

    state.dismissToast()
    state.markReady(ready("0.2.0"))
    XCTAssertFalse(state.toastVisible, "同一バージョンの再 ready では再表示しない")

    state.markReady(ready("0.3.0"))
    XCTAssertTrue(state.toastVisible, "別バージョンなら再び一度だけ出る")
  }

  func testSettleTransientPhase() {
    let state = makeState()
    state.beginCheck()
    state.settleTransientPhase()
    XCTAssertEqual(state.phase, .idle, "確認中のまま終わったら idle へ")

    state.beginDownload()
    state.settleTransientPhase()
    XCTAssertEqual(state.phase, .idle, "ready 前の DL 中断も idle へ")

    state.markReady(ready())
    state.beginCheck()
    state.settleTransientPhase()
    XCTAssertEqual(state.phase, .readyToRestart, "適用待ちがあれば確認中からもそこへ戻す")

    state.beginDownload()
    state.settleTransientPhase()
    XCTAssertEqual(state.phase, .readyToRestart, "適用待ちがあれば DL 中からもそこへ戻す")

    state.markUpToDate()
    state.settleTransientPhase()
    XCTAssertEqual(state.phase, .upToDate, "確定状態（最新）は畳まない")
  }

  func testToggleCallbacksFireOnChange() {
    let state = makeState()
    var received: [Bool] = []
    state.onAutoCheckChange = { received.append($0) }

    state.autoCheck = true
    XCTAssertEqual(received, [])

    state.autoCheck = false
    state.autoCheck = true
    XCTAssertEqual(received, [false, true])
  }

  func testCheckAvailabilityResolvesUnstartedApartFromBusy() {
    XCTAssertEqual(
      UpdateState.CheckAvailability.resolve(started: true, updaterCanCheck: true), .available)
    XCTAssertEqual(
      UpdateState.CheckAvailability.resolve(started: true, updaterCanCheck: false), .busy,
      "起動済みで受け付けない＝セッション進行中")
    XCTAssertEqual(
      UpdateState.CheckAvailability.resolve(started: false, updaterCanCheck: false), .unavailable,
      "未起動は進行中ではない")
    XCTAssertEqual(
      UpdateState.CheckAvailability.resolve(started: false, updaterCanCheck: true), .unavailable,
      "未起動なら Sparkle 側の可否に依らず不活性")
  }

  func testSeedLastCheckDoesNotOverwrite() {
    let state = makeState()
    let seeded = Date(timeIntervalSince1970: 1000)
    state.seedLastCheck(seeded)
    XCTAssertEqual(state.lastCheck, seeded)

    state.markUpToDate(at: Date(timeIntervalSince1970: 2000))
    state.seedLastCheck(Date(timeIntervalSince1970: 3000))
    XCTAssertEqual(state.lastCheck, Date(timeIntervalSince1970: 2000), "確定済みの最終確認は seed で上書きしない")
  }
}
