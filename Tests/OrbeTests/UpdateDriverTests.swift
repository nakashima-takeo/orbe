import OrbeTestSupport
import Sparkle
import XCTest

@testable import Orbe

@MainActor
final class UpdateDriverTests: OrbeTestCase {

  private func makeState() -> UpdateState { UpdateState(currentVersion: "0.1.0") }

  private func dummyUpdater() -> SPUUpdater {
    SPUUpdater(
      hostBundle: .main, applicationBundle: .main,
      userDriver: UpdateUserDriver(state: makeState()), delegate: nil)
  }

  func testDidNotFindUpdateMapsToUpToDate() {
    XCTAssertTrue(UpdaterService.instancesRespond(to: Selector("updaterDidNotFindUpdate:error:")))

    let service = UpdaterService()
    XCTAssertEqual(service.state.phase, .idle, "確認前は idle")

    let before = Date()
    service.updaterDidNotFindUpdate(
      dummyUpdater(),
      error: NSError(
        domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue), userInfo: nil))

    XCTAssertEqual(service.state.phase, .upToDate)
    XCTAssertGreaterThanOrEqual(
      service.state.lastCheck ?? .distantPast, before,
      "確認した時刻へ更新される")
  }

  func testWillInstallUpdateOnQuitMapsToReadyAndKeepsImmediateHandler() {
    let service = UpdaterService()
    var installed = 0
    let handled = service.updater(
      dummyUpdater(), willInstallUpdateOnQuit: SUAppcastItem.empty(),
      immediateInstallationBlock: { installed += 1 })

    XCTAssertTrue(handled, "YES＝即時適用ハンドラを預かり、pending 中の再チェックも止める")
    XCTAssertEqual(service.state.phase, .readyToRestart)
    XCTAssertTrue(service.state.toastVisible, "サイレント staged でもトーストは一度立つ")

    service.installAndRelaunch()
    XCTAssertEqual(installed, 1, "「今すぐ再起動」は預かった即時適用ハンドラを呼ぶ")
  }

  func testDriverReadyDismissReplyThenTeardownKeepsReady() {
    let state = makeState()
    let driver = UpdateUserDriver(state: state)
    state.markReady(UpdateState.ReadyInfo(version: "0.2.0", notes: nil, date: nil, size: 0))

    var choices: [SPUUserUpdateChoice] = []
    driver.showReady { choices.append($0) }
    XCTAssertEqual(choices, [.dismiss], "自動適用オンは保留せず dismiss（終了時適用）を即応答する")

    driver.dismissUpdateInstallation()
    XCTAssertEqual(state.phase, .readyToRestart, "セッション終了が適用待ちを clobber しない")
  }

  func testDriverReadyHoldsReplyWhenAutoInstallOff() {
    let state = makeState()
    state.autoInstallOnQuit = false
    let driver = UpdateUserDriver(state: state)
    state.markReady(UpdateState.ReadyInfo(version: "0.2.0", notes: nil, date: nil, size: 0))

    var choices: [SPUUserUpdateChoice] = []
    driver.showReady { choices.append($0) }
    XCTAssertEqual(choices, [], "オフのときは reply を保留する（再起動ボタンからのみ）")

    XCTAssertTrue(driver.hasPendingInstallReply)
    driver.consumePendingInstallReply()
    XCTAssertEqual(choices, [.install])
    XCTAssertFalse(driver.hasPendingInstallReply, "消費したら残さない")
  }

  func testRetryTerminationResendsRepeatedly() {
    let driver = UpdateUserDriver(state: makeState())
    XCTAssertFalse(driver.hasRetryTermination, "終了要求を待つセッションが無ければ再送先も無い")

    var retried = 0
    driver.showInstallingUpdate(
      withApplicationTerminated: false, retryTerminatingApplication: { retried += 1 })

    XCTAssertTrue(driver.hasRetryTermination)
    driver.retryTermination()
    XCTAssertEqual(retried, 1)
    driver.retryTermination()
    XCTAssertEqual(retried, 2, "呼んでも破棄しない（SPUUserDriver.h: 複数回呼んでよい）")
    XCTAssertTrue(driver.hasRetryTermination)
  }

  func testRetryTerminationNotHeldWhenApplicationTerminated() {
    let driver = UpdateUserDriver(state: makeState())
    driver.showInstallingUpdate(
      withApplicationTerminated: true, retryTerminatingApplication: { XCTFail("呼んではならない") })

    XCTAssertFalse(driver.hasRetryTermination)
    driver.retryTermination()
  }

  func testRetryTerminationDroppedOnSessionTeardown() {
    let driver = UpdateUserDriver(state: makeState())
    driver.showInstallingUpdate(
      withApplicationTerminated: false, retryTerminatingApplication: { XCTFail("セッション終了後に呼ばない") })

    driver.dismissUpdateInstallation()
    XCTAssertFalse(driver.hasRetryTermination)
    driver.retryTermination()
  }

  func testRestartLandingHoldsInsteadOfLeavingRequestBehind() {
    typealias Landing = UpdaterService.RestartLanding

    XCTAssertEqual(
      Landing.resolve(
        hasRetryTermination: false, hasImmediateInstall: false, hasPendingInstallReply: false,
        availability: .busy), .hold)
    XCTAssertEqual(
      Landing.resolve(
        hasRetryTermination: false, hasImmediateInstall: false, hasPendingInstallReply: false,
        availability: .available), .resumeCheck)
    XCTAssertEqual(
      Landing.resolve(
        hasRetryTermination: false, hasImmediateInstall: false, hasPendingInstallReply: true,
        availability: .busy), .pendingInstallReply)
    XCTAssertEqual(
      Landing.resolve(
        hasRetryTermination: true, hasImmediateInstall: true, hasPendingInstallReply: true,
        availability: .busy), .retryTermination)
    XCTAssertEqual(
      Landing.resolve(
        hasRetryTermination: false, hasImmediateInstall: true, hasPendingInstallReply: true,
        availability: .unavailable), .immediateInstall)
    XCTAssertEqual(
      Landing.resolve(
        hasRetryTermination: false, hasImmediateInstall: false, hasPendingInstallReply: false,
        availability: .unavailable), .inactive)
  }

  func testWillInstallUpdateOnQuitDrainsHeldRestartPress() {
    let service = UpdaterService()
    service.pendingRestart = true

    let installed = expectation(description: "預かった押下が即時適用へ着地する")
    _ = service.updater(
      dummyUpdater(), willInstallUpdateOnQuit: SUAppcastItem.empty(),
      immediateInstallationBlock: { installed.fulfill() })

    wait(for: [installed], timeout: 1)
    XCTAssertFalse(service.pendingRestart, "消化した押下は残さない")
    XCTAssertFalse(service.driver.installRequested, "セッションを越えて残る要求を立てない")
  }

  func testAvailabilityChangeDrainsHeldRestartPress() {
    let service = UpdaterService()
    var retried = 0
    service.driver.showInstallingUpdate(
      withApplicationTerminated: false, retryTerminatingApplication: { retried += 1 })
    service.pendingRestart = true

    XCTAssertEqual(retried, 0, "可否が変わるまでは撃たない")

    service.updaterAvailabilityDidChange()

    XCTAssertEqual(retried, 1, "預かった押下は可否の変化で消化されて着地する")
    XCTAssertFalse(service.pendingRestart, "消化した押下は残さない")
  }

  func testAvailabilityChangeDoesNotRestartWithoutPress() {
    let service = UpdaterService()
    service.driver.showInstallingUpdate(
      withApplicationTerminated: false,
      retryTerminatingApplication: { XCTFail("押していないのに終了要求を送ってはならない") })

    service.updaterAvailabilityDidChange()

    XCTAssertFalse(service.pendingRestart)
  }

  func testAvailabilityChangeMirrorsAvailabilityToState() {
    let service = UpdaterService()
    service.state.setCheckAvailability(.available)

    service.updaterAvailabilityDidChange()

    XCTAssertEqual(
      service.state.checkAvailability, .unavailable, "起動ゲートを通っていない現在値を写す")
  }

  func testWillInstallUpdateOnQuitDoesNotRestartWithoutPress() {
    let service = UpdaterService()
    _ = service.updater(
      dummyUpdater(), willInstallUpdateOnQuit: SUAppcastItem.empty(),
      immediateInstallationBlock: { XCTFail("押していないのに再起動してはならない") })

    nextTurn()
  }

  func testUnstartedServiceReportsUnavailableNotBusy() {
    let service = UpdaterService()
    service.startIfPermitted()

    XCTAssertFalse(service.started, "テストバンドルには SUFeedURL が無く起動ゲートを通らない")
    XCTAssertEqual(service.state.checkAvailability, .unavailable)
    XCTAssertFalse(service.state.canCheckNow)
    XCTAssertEqual(
      UpdateCheckNowAppearance.resolve(service.state), .dimmed,
      "確認は走っていないので「確認中…」を名乗らない")
  }

  func testLastCheckStaysEmptyWhenUpdaterDoesNotStart() {
    let backend = FakeUpdateBackend(lastUpdateCheckDate: Date(timeIntervalSince1970: 1000))
    let service = UpdaterService(makeBackend: { _, _ in backend })
    service.startIfPermitted()
    service.checkForUpdates()

    XCTAssertEqual(backend.startCount, 0)
    XCTAssertEqual(backend.checkForUpdatesCount, 0)
    XCTAssertEqual(service.state.checkAvailability, .unavailable)
    XCTAssertNil(service.state.lastCheck, "走っていない確認の記録をモデルが持たない")
  }

  func testToggleChangesPersistToInjectedPreferencesAndBackend() {
    let preferences = InMemoryPreferences()
    preferences.set(false, forKey: "OrbeUpdateAutoDownload")
    let backend = FakeUpdateBackend(automaticallyChecksForUpdates: false)

    let service = UpdaterService(preferences: preferences, makeBackend: { _, _ in backend })

    XCTAssertFalse(service.state.autoCheck)
    XCTAssertFalse(service.state.autoDownload)
    XCTAssertTrue(service.state.autoInstallOnQuit)
    XCTAssertFalse(backend.automaticallyDownloadsUpdates)

    service.state.autoCheck = true
    service.state.autoDownload = true
    XCTAssertTrue(backend.automaticallyChecksForUpdates)
    XCTAssertEqual(preferences.bool(forKey: "OrbeUpdateAutoDownload"), true)
    XCTAssertTrue(backend.automaticallyDownloadsUpdates)

    service.state.autoInstallOnQuit = false
    XCTAssertEqual(preferences.bool(forKey: "OrbeUpdateAutoInstallOnQuit"), false)
    XCTAssertFalse(backend.automaticallyDownloadsUpdates)
  }
}
