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
    defer { screen.controller.finalizeHarnessForTermination() }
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
    defer { screen.controller.finalizeHarnessForTermination() }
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
    defer { screen.controller.finalizeHarnessForTermination() }
    let backend = FakeLoginItemBackend(status: .off)
    screen.start(.interactive, launchedBy: .restoration, loginItem: backend.loginItem(.release))
    backend.waitForResults()
    XCTAssertEqual(backend.registerCount, 1)
    XCTAssertFalse(screen.window.isOpen)
  }

  func testOtherLaunchesDecideTheScreenAtOnceWhateverTheStatus() {
    let screen = LaunchScreen()
    defer { screen.controller.finalizeHarnessForTermination() }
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
    defer { screen.controller.finalizeHarnessForTermination() }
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

  func testTheAppHidesOnlyOnceAnotherAppIsInFront() {
    let screen = LaunchScreen()
    defer { screen.controller.finalizeHarnessForTermination() }
    let others: [(name: String, app: NSRunningApplication?)] = [
      ("なし", nil), ("自分", RunningAppFake(.regular, isCurrent: true)),
      ("Dock に出ないアプリ", RunningAppFake(.accessory)),
    ]
    for (mode, origin) in launchesWithTheScreenClosed {
      for (front, app) in others {
        for hiddenByMacOS in [true, false] {
          let name = "\(mode) \(String(describing: origin)) \(front) \(hiddenByMacOS)"
          screen.startClosed(mode, launchedBy: origin, inFront: app, isHidden: hiddenByMacOS)
          for (_, app) in others { screen.didActivate(app) }
          screen.didUnhide()
          screen.didBecomeActive()
          XCTAssertEqual(screen.hideCount, 0, name)
          XCTAssertFalse(screen.window.isOpen, name)

          screen.didActivate(RunningAppFake(.regular))
          screen.didActivate(RunningAppFake(.regular))
          XCTAssertEqual(screen.hideCount, 1, name)
          XCTAssertFalse(screen.window.isOpen, name)

          screen.didBecomeActive()
          XCTAssertTrue(screen.window.isOpen, name)
        }
      }
    }
  }

  func testAHiddenAppOpensItsScreenWhenItComesToTheFrontUnhidden() {
    let screen = LaunchScreen()
    defer { screen.controller.finalizeHarnessForTermination() }
    for (mode, origin) in launchesWithTheScreenClosed {
      for hiddenByMacOS in [true, false] {
        let name = "\(mode) \(String(describing: origin)) \(hiddenByMacOS)"
        screen.startClosed(
          mode, launchedBy: origin, inFront: RunningAppFake(.regular), isHidden: hiddenByMacOS)
        XCTAssertEqual(screen.hideCount, 1, name)

        screen.isHidden = true
        screen.didBecomeActive()
        XCTAssertFalse(screen.window.isOpen, name)
        screen.didUnhide()
        XCTAssertFalse(screen.window.isOpen, name)
        screen.didBecomeActive()
        XCTAssertTrue(screen.window.isOpen, name)
      }
    }
  }

  func testAScreenTheUserOpenedWhileWaitingIsNotHiddenWhenAnotherAppComesToTheFront() {
    let screen = LaunchScreen()
    defer { screen.controller.finalizeHarnessForTermination() }
    for (mode, origin) in launchesWithTheScreenClosed {
      let name = "\(mode) \(String(describing: origin))"
      screen.startClosed(mode, launchedBy: origin, inFront: nil)
      screen.window.bringToFront()
      screen.didActivate(RunningAppFake(.regular))
      XCTAssertEqual(
        screen.hideCount, 0,
        "\(name): testTheAppHidesOnlyOnceAnotherAppIsInFront の対の確認: 開いていなければ、ここで隠れる")
      XCTAssertTrue(screen.window.isOpen, name)
    }
  }

  func testAnAppWaitingForTheReasonNeitherOpensNorHidesAsTheFrontMoves() {
    let screen = LaunchScreen()
    defer { screen.controller.finalizeHarnessForTermination() }
    screen.start(.interactive, launchedBy: nil, loginItem: nil)
    screen.didBecomeActive()
    screen.didActivate(RunningAppFake(.regular))
    XCTAssertFalse(screen.window.isOpen)
    XCTAssertEqual(screen.hideCount, 0)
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

private final class RunningAppFake: NSRunningApplication {
  private let policy: NSApplication.ActivationPolicy
  private let isCurrent: Bool

  init(_ policy: NSApplication.ActivationPolicy, isCurrent: Bool = false) {
    self.policy = policy
    self.isCurrent = isCurrent
    super.init()
  }

  override var activationPolicy: NSApplication.ActivationPolicy { policy }

  override func isEqual(_ object: Any?) -> Bool {
    isCurrent ? NSRunningApplication.current.isEqual(object) : super.isEqual(object)
  }
}

@MainActor
private final class LaunchScreen {
  let window = OrbeWindowFake()
  let controller: WindowController
  private(set) var hideCount = 0
  var isHidden = false
  private var delegate: AppDelegate?
  private var workspaceNotifications = NotificationCenter()

  init() {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    controller = WindowController(window: window, terminals: TabTerminalsFake())
  }

  func start(
    _ mode: AppLaunchMode, launchedBy origin: LaunchOrigin?, loginItem: LoginItem?,
    inFront app: NSRunningApplication? = RunningAppFake(.regular)
  ) {
    window.isScreenOpen = false
    window.bringToFrontCount = 0
    hideCount = 0
    controller.loginItem = loginItem
    let delegate = AppDelegate(launchMode: mode)
    delegate.hideApp = { [weak self] in self?.hideCount += 1 }
    delegate.isGlobalCmdTapPermitted = { false }
    delegate.isAppHidden = { [weak self] in self?.isHidden == true }
    delegate.frontmostApp = { app }
    workspaceNotifications = NotificationCenter()
    delegate.workspaceNotifications = workspaceNotifications
    if let origin { delegate.launched(by: origin) }
    delegate.windowController = controller
    delegate.startScreen()
    self.delegate = delegate
  }

  func startClosed(
    _ mode: AppLaunchMode, launchedBy origin: LaunchOrigin?,
    inFront app: NSRunningApplication?, isHidden: Bool = false
  ) {
    self.isHidden = isHidden
    let backend = FakeLoginItemBackend(status: .on)
    start(mode, launchedBy: origin, loginItem: backend.loginItem(.dev), inFront: app)
    backend.waitForResults()
  }

  func launched(by origin: LaunchOrigin) { delegate?.launched(by: origin) }

  func didActivate(_ app: NSRunningApplication?) {
    workspaceNotifications.post(
      name: NSWorkspace.didActivateApplicationNotification, object: nil,
      userInfo: app.map { [NSWorkspace.applicationUserInfoKey: $0] })
  }

  func didUnhide() {
    isHidden = false
    delegate?.applicationDidUnhide(Notification(name: NSApplication.didUnhideNotification))
  }

  func didBecomeActive() {
    delegate?.applicationDidBecomeActive(
      Notification(name: NSApplication.didBecomeActiveNotification))
  }
}

extension FakeLoginItemBackend {
  fileprivate func loginItem(_ channel: OrbePaths.Channel) -> LoginItem {
    LoginItem(backend: self, channel: channel, queue: queue)
  }
}
