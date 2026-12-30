import AppKit
import OrbePaths
import XCTest

@testable import Orbe

@MainActor
final class LaunchOriginTests: OrbeTestCase {
  private let marksOfLoginItem = [Int(keyAEPropData): Int(keyAELaunchedAsLogInItem)]
  private let marksOfRestoration = [Int(keyAERestoreAppState): Int(kAEYes)]

  private func event(_ id: Int, _ marks: [Int: Int] = [:]) -> NSAppleEventDescriptor {
    let event = NSAppleEventDescriptor(
      eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(id), targetDescriptor: nil,
      returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    for (keyword, value) in marks {
      event.setParam(
        NSAppleEventDescriptor(typeCode: OSType(value)), forKeyword: AEKeyword(keyword))
    }
    return event
  }

  func testOnlyAnOpenEventMarkedByMacOSIsNotTheUser() {
    func origin(_ id: Int, _ marks: [Int: Int] = [:]) -> LaunchOrigin {
      let event = event(id, marks)
      return withExtendedLifetime(event) { LaunchOrigin(event.aeDesc) }
    }
    let open = Int(kAEOpenApplication)
    let reopen = Int(kAEReopenApplication)

    XCTAssertEqual(origin(open, marksOfLoginItem), .loginItem)
    XCTAssertEqual(
      origin(open, marksOfLoginItem.merging(marksOfRestoration) { first, _ in first }), .loginItem)
    XCTAssertEqual(origin(open, marksOfRestoration), .restoration)

    XCTAssertEqual(origin(open), .user)
    XCTAssertEqual(origin(open, [Int(keyAEPropData): Int(keyAELaunchedAsServiceItem)]), .user)
    XCTAssertEqual(origin(open, [Int(keyAERestoreAppState): Int(kAENo)]), .user)
    XCTAssertEqual(origin(reopen, marksOfLoginItem), .user)
    XCTAssertEqual(origin(reopen, marksOfRestoration), .user)
    XCTAssertEqual(LaunchOrigin(nil), .user)
  }

  func testOnlyTheFirstEventIsReportedAndEveryEventIsLeftToAppKit() throws {
    var registered: AEEventHandlerUPP?
    func readRegistered() -> OSErr {
      AEGetSpecialHandler(AEKeyword(keyPreDispatch), &registered, false)
    }
    XCTAssertEqual(readRegistered(), OSErr(errAEHandlerNotFound))
    var origins: [LaunchOrigin] = []
    LaunchEvent.observeFirst { origins.append($0) }
    XCTAssertEqual(readRegistered(), OSErr(noErr))
    let handler = try XCTUnwrap(registered)
    for marks in [marksOfLoginItem, [:]] {
      let event = event(Int(kAEOpenApplication), marks)
      let result = withExtendedLifetime(event) { handler(event.aeDesc, nil, nil) }
      XCTAssertEqual(result, OSErr(errAEEventNotHandled))
      XCTAssertEqual(readRegistered(), OSErr(errAEHandlerNotFound), "ほかのテストに受け手を残している")
    }
    XCTAssertEqual(origins, [.loginItem])
  }

  func testTheScreenIsTheSameWheneverTheEventArrives() {
    let screen = LaunchScreen()
    defer { screen.controller.session.finalizeHarnessForTermination() }
    let launches: [(launch: (origin: LaunchOrigin, status: LoginItem.Status?), opens: Bool)] = [
      ((.user, .on), true), ((.user, .off), true), ((.user, nil), true),
      ((.loginItem, .on), false), ((.loginItem, .off), false), ((.loginItem, nil), false),
      ((.restoration, .on), false), ((.restoration, .off), true),
      ((.restoration, .disabledInSystemSettings), true), ((.restoration, nil), true),
    ]
    for (launch, opens) in launches {
      for arrival in Arrival.allCases {
        let backend = launch.status.map { FakeLoginItemBackend(status: $0) }
        let name = "\(launch) \(arrival)"
        screen.start(
          .interactive, launchedBy: arrival == .beforeLaunch ? launch.origin : nil,
          loginItem: backend?.loginItem(.dev))
        if arrival == .afterStatus { backend?.waitForResults() }
        if arrival != .beforeLaunch {
          XCTAssertFalse(screen.window.isOpen, name)
          XCTAssertEqual(screen.hideCount, 0, name)
          screen.launched(by: launch.origin)
        }
        if arrival != .afterStatus { backend?.waitForResults() }

        XCTAssertEqual(screen.window.isOpen, opens, name)
        XCTAssertEqual(screen.hideCount, opens ? 0 : 1, name)
        XCTAssertEqual(screen.window.bringToFrontCount, opens ? 1 : 0, name)
      }
    }
  }

  func testARestorationOpensOrClosesTheScreenOnceTheStatusIsKnown() {
    let screen = LaunchScreen()
    defer { screen.controller.session.finalizeHarnessForTermination() }
    for (status, opens) in [
      (LoginItem.Status.on, false), (.off, true), (.disabledInSystemSettings, true),
    ] {
      let backend = FakeLoginItemBackend(status: status)
      screen.start(.interactive, launchedBy: .restoration, loginItem: backend.loginItem(.dev))
      XCTAssertFalse(screen.window.isOpen, "\(status)")
      XCTAssertEqual(screen.hideCount, 0, "\(status)")

      backend.waitForResults()
      XCTAssertEqual(
        screen.window.isOpen, opens,
        "\(status): testOtherLaunchesDecideTheScreenAtOnceWhateverTheStatus・"
          + "testAScreenTheUserOpenedStaysAsItIsWhenTheEventAndTheStatusArrive・"
          + "testARestorationThatRegistersTheLoginItemKeepsTheScreenClosed の対の確認: "
          + "状態が届くと、同じ時点で画面が出る。遅れるなら、それらのテストの確認の時点も見直す")
      XCTAssertEqual(screen.hideCount, opens ? 0 : 1, "\(status)")
    }
  }

  func testARestorationThatRegistersTheLoginItemKeepsTheScreenClosed() {
    let screen = LaunchScreen()
    defer { screen.controller.session.finalizeHarnessForTermination() }
    let backend = FakeLoginItemBackend(status: .off)
    screen.start(.interactive, launchedBy: .restoration, loginItem: backend.loginItem(.release))
    backend.waitForResults()
    XCTAssertEqual(backend.registerCount, 1)
    XCTAssertFalse(screen.window.isOpen)
  }

  func testOtherLaunchesDecideTheScreenAtOnceWhateverTheStatus() {
    let screen = LaunchScreen()
    defer { screen.controller.session.finalizeHarnessForTermination() }
    let launches: [(launch: (mode: AppLaunchMode, origin: LaunchOrigin?), opens: Bool?)] = [
      ((.interactive, .user), true), ((.interactive, .loginItem), false),
      ((.screenClosed, nil), false), ((.backgroundOnly, nil), nil),
    ]
    for (launch, opens) in launches {
      for status in [LoginItem.Status.on, .off] {
        let backend = FakeLoginItemBackend(status: status)
        screen.start(launch.mode, launchedBy: launch.origin, loginItem: backend.loginItem(.dev))
        XCTAssertEqual(screen.window.isOpen, opens == true, "\(launch) \(status)")
        XCTAssertEqual(screen.hideCount, opens == false ? 1 : 0, "\(launch) \(status)")

        screen.window.isScreenOpen = false
        backend.waitForResults()
        XCTAssertFalse(screen.window.isOpen, "\(launch) \(status)")
        XCTAssertEqual(screen.hideCount, opens == false ? 1 : 0, "\(launch) \(status)")
        XCTAssertEqual(backend.excludeCount, status == .on ? 1 : 0, "\(launch) \(status)")
      }
    }
  }

  func testAScreenTheUserOpenedStaysAsItIsWhenTheEventAndTheStatusArrive() {
    let screen = LaunchScreen()
    defer { screen.controller.session.finalizeHarnessForTermination() }
    for origin in [LaunchOrigin.user, .loginItem, .restoration] {
      for status in [LoginItem.Status.on, .off] {
        for staysOpen in [true, false] {
          let backend = FakeLoginItemBackend(status: status)
          let name = "\(origin) \(status) \(staysOpen)"
          screen.start(.interactive, launchedBy: nil, loginItem: backend.loginItem(.dev))
          screen.window.bringToFront()
          screen.window.isScreenOpen = staysOpen

          screen.launched(by: origin)
          backend.waitForResults()
          XCTAssertEqual(screen.window.bringToFrontCount, 1, name)
          XCTAssertEqual(screen.hideCount, 0, name)
        }
      }
    }
  }

  func testTheAppHidesOnlyOnceItCanHandOverTheFront() {
    let screen = LaunchScreen()
    defer { screen.controller.session.finalizeHarnessForTermination() }
    for (mode, origin) in launchesWithTheScreenClosed {
      let name = "\(mode) \(String(describing: origin))"
      screen.startClosed(mode, launchedBy: origin, canHandOverFront: false)
      screen.appsDidChange()
      screen.didUnhide()
      XCTAssertEqual(screen.hideCount, 0, name)
      XCTAssertFalse(screen.window.isOpen, name)

      screen.canHandOverFront = true
      screen.appsDidChange()
      screen.appsDidChange()
      XCTAssertEqual(
        screen.hideCount, 1,
        "\(name): testAScreenTheUserOpenedWhileWaitingIsNotHidden の対の確認: "
          + "前面を渡せるようになると、同じ時点で隠れる。遅れるなら、そのテストの確認の時点も見直す")
      XCTAssertFalse(screen.window.isOpen, name)
    }
  }

  func testAnAppHiddenAtLaunchOpensItsScreenWhenUnhidden() {
    let screen = LaunchScreen()
    defer { screen.controller.session.finalizeHarnessForTermination() }
    for (mode, origin) in launchesWithTheScreenClosed {
      let name = "\(mode) \(String(describing: origin))"
      screen.startClosed(mode, launchedBy: origin, canHandOverFront: true)
      XCTAssertEqual(screen.hideCount, 1, name)
      XCTAssertFalse(screen.window.isOpen, name)

      screen.didUnhide()
      XCTAssertTrue(
        screen.window.isOpen,
        "\(name): testTheAppHidesOnlyOnceItCanHandOverTheFront・"
          + "testAnAppWaitingForTheReasonStaysClosedWhenUnhidden の対の確認: "
          + "隠した後は、解除と同じ時点で開く。遅れるなら、それらのテストの確認の時点も見直す")
    }
  }

  func testAScreenTheUserOpenedWhileWaitingIsNotHidden() {
    let screen = LaunchScreen()
    defer { screen.controller.session.finalizeHarnessForTermination() }
    for (mode, origin) in launchesWithTheScreenClosed {
      let name = "\(mode) \(String(describing: origin))"
      screen.startClosed(mode, launchedBy: origin, canHandOverFront: false)
      screen.window.bringToFront()
      screen.canHandOverFront = true
      screen.appsDidChange()
      XCTAssertEqual(screen.hideCount, 0, name)

      screen.window.isScreenOpen = false
      screen.didUnhide()
      XCTAssertTrue(screen.window.isOpen, "\(name): 隠す前に開いて閉じた画面が、解除で開かない")
    }
  }

  func testAnAppWaitingForTheReasonStaysClosedWhenUnhidden() {
    let screen = LaunchScreen()
    defer { screen.controller.session.finalizeHarnessForTermination() }
    screen.start(.interactive, launchedBy: nil, loginItem: nil)
    screen.didUnhide()
    XCTAssertFalse(screen.window.isOpen)
  }

  func testPalettesOpenTheScreenWhileTheAppWaitsToHide() {
    let screen = LaunchScreen()
    defer { screen.controller.session.finalizeHarnessForTermination() }
    var updateChecks = 0
    screen.controller.updateState.onCheckNow = { updateChecks += 1 }

    screen.startClosed(.screenClosed, launchedBy: nil, canHandOverFront: false)
    screen.delegate.toggleAttentionPalette()
    XCTAssertTrue(screen.window.isOpen)
    XCTAssertEqual(screen.controller.presentedOverlay, .attentionPalette)
    screen.window.isScreenOpen = false
    screen.delegate.toggleAttentionPalette()
    XCTAssertTrue(screen.window.isOpen)
    XCTAssertEqual(screen.controller.presentedOverlay, .attentionPalette, "閉じた画面で開いていたパレットが、開くと消える")

    screen.startClosed(.screenClosed, launchedBy: nil, canHandOverFront: false)
    screen.delegate.checkForUpdates(nil)
    XCTAssertTrue(screen.window.isOpen)
    XCTAssertEqual(screen.controller.presentedOverlay, .settingsPalette)
    XCTAssertEqual(updateChecks, 1)
  }

  private let launchesWithTheScreenClosed: [(AppLaunchMode, LaunchOrigin?)] = [
    (.interactive, .loginItem), (.interactive, .restoration), (.screenClosed, nil),
  ]
}

private enum Arrival: CaseIterable {
  case beforeLaunch
  case afterLaunch
  case afterStatus
}

@MainActor
private final class LaunchScreen {
  let window = OrbeWindowFake()
  let controller: WindowController
  private(set) var delegate = AppDelegate()
  private(set) var hideCount = 0
  private(set) var appsDidChange: () -> Void = {}
  var canHandOverFront = true

  init() {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    controller = WindowController(window: window, terminals: TabTerminalsFake())
  }

  func start(_ mode: AppLaunchMode, launchedBy origin: LaunchOrigin?, loginItem: LoginItem?) {
    window.startUnopened()
    hideCount = 0
    controller.loginItem = loginItem
    delegate = AppDelegate(launchMode: mode)
    delegate.hideApp = { [weak self] in self?.hideCount += 1 }
    delegate.canHandOverFront = { [weak self] in self?.canHandOverFront == true }
    delegate.observeApps = { [weak self] onChange in
      self?.appsDidChange = onChange
      return []
    }
    if let origin { delegate.launched(by: origin) }
    delegate.windowController = controller
    delegate.startScreen()
  }

  func startClosed(
    _ mode: AppLaunchMode, launchedBy origin: LaunchOrigin?, canHandOverFront: Bool
  ) {
    self.canHandOverFront = canHandOverFront
    let backend = FakeLoginItemBackend(status: .on)
    start(mode, launchedBy: origin, loginItem: backend.loginItem(.dev))
    backend.waitForResults()
  }

  func launched(by origin: LaunchOrigin) { delegate.launched(by: origin) }

  func didUnhide() {
    delegate.applicationDidUnhide(Notification(name: NSApplication.didUnhideNotification))
  }
}

extension FakeLoginItemBackend {
  fileprivate func loginItem(_ channel: OrbePaths.Channel) -> LoginItem {
    LoginItem(backend: self, channel: channel, queue: queue)
  }
}
