import AppKit
import OrbePaths
import XCTest

@testable import Orbe

@MainActor
final class LaunchOriginTests: OrbeTestCase {
  func testOnlyAnOpenEventMarkedByMacOSIsNotTheUser() {
    func event(_ id: Int, _ parameters: [Int: Int] = [:]) -> NSAppleEventDescriptor {
      let event = NSAppleEventDescriptor(
        eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(id), targetDescriptor: nil,
        returnID: AEReturnID(kAutoGenerateReturnID),
        transactionID: AETransactionID(kAnyTransactionID))
      for (keyword, value) in parameters {
        event.setParam(
          NSAppleEventDescriptor(typeCode: OSType(value)), forKeyword: AEKeyword(keyword))
      }
      return event
    }
    let open = Int(kAEOpenApplication)
    let reopen = Int(kAEReopenApplication)
    let login = [Int(keyAEPropData): Int(keyAELaunchedAsLogInItem)]
    let restores = [Int(keyAERestoreAppState): Int(kAEYes)]

    XCTAssertEqual(LaunchOrigin(event(open, login)), .loginItem)
    XCTAssertEqual(
      LaunchOrigin(event(open, login.merging(restores) { first, _ in first })), .loginItem)
    XCTAssertEqual(LaunchOrigin(event(open, restores)), .restoration)

    XCTAssertEqual(LaunchOrigin(event(open)), .user)
    XCTAssertEqual(
      LaunchOrigin(event(open, [Int(keyAEPropData): Int(keyAELaunchedAsServiceItem)])), .user)
    XCTAssertEqual(LaunchOrigin(event(open, [Int(keyAERestoreAppState): Int(kAENo)])), .user)
    XCTAssertEqual(LaunchOrigin(event(reopen, login)), .user)
    XCTAssertEqual(LaunchOrigin(event(reopen, restores)), .user)
    XCTAssertEqual(LaunchOrigin(nil), .user)
  }

  func testTheScreenOpensAtOnceOnlyForTheUserOrWithoutALoginItem() {
    let screen = LaunchScreen()
    defer { screen.controller.finalizeHarnessForTermination() }
    let launches: [(launch: (mode: AppLaunchMode, origin: LaunchOrigin), opens: Bool?)] = [
      ((.interactive, .user), true), ((.interactive, .loginItem), false),
      ((.interactive, .restoration), true), ((.screenClosed, .user), false),
      ((.screenClosed, .restoration), false), ((.backgroundOnly, .user), nil),
      ((.backgroundOnly, .restoration), nil),
    ]
    for (launch, opens) in launches {
      screen.start(launch.mode, launchedBy: launch.origin, loginItem: nil)
      XCTAssertEqual(screen.window.isOpen, opens == true, "\(launch)")
      XCTAssertEqual(screen.hideCount, opens == false ? 1 : 0, "\(launch)")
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
          + "testTheStatusLeavesAScreenTheUserOpenedAloneEvenAfterItIsClosed・"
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
    let launches: [(launch: (mode: AppLaunchMode, origin: LaunchOrigin), opens: Bool?)] = [
      ((.interactive, .user), true), ((.interactive, .loginItem), false),
      ((.screenClosed, .restoration), false), ((.backgroundOnly, .restoration), nil),
    ]
    for (launch, opens) in launches {
      for status in [LoginItem.Status.on, .off] {
        let backend = FakeLoginItemBackend(status: status)
        screen.start(launch.mode, launchedBy: launch.origin, loginItem: backend.loginItem(.dev))
        XCTAssertEqual(screen.window.isOpen, opens == true, "\(launch) \(status)")

        screen.window.isScreenOpen = false
        backend.waitForResults()
        XCTAssertFalse(screen.window.isOpen, "\(launch) \(status)")
        XCTAssertEqual(screen.hideCount, opens == false ? 1 : 0, "\(launch) \(status)")
        XCTAssertEqual(backend.excludeCount, status == .on ? 1 : 0, "\(launch) \(status)")
      }
    }
  }

  func testTheStatusLeavesAScreenTheUserOpenedAloneEvenAfterItIsClosed() {
    let screen = LaunchScreen()
    defer { screen.controller.finalizeHarnessForTermination() }
    for status in [LoginItem.Status.on, .off] {
      for staysOpen in [true, false] {
        let backend = FakeLoginItemBackend(status: status)
        screen.start(.interactive, launchedBy: .restoration, loginItem: backend.loginItem(.dev))
        screen.window.bringToFront()
        screen.window.isScreenOpen = staysOpen
        let count = screen.window.bringToFrontCount

        backend.waitForResults()
        XCTAssertEqual(screen.window.bringToFrontCount, count, "\(status) \(staysOpen)")
        XCTAssertEqual(screen.hideCount, 0, "\(status) \(staysOpen)")
      }
    }
  }
}

@MainActor
private final class LaunchScreen {
  let window = OrbeWindowFake()
  let controller: WindowController
  private(set) var hideCount = 0
  private var delegate: AppDelegate?

  init() {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    controller = WindowController(window: window, terminals: TabTerminalsFake())
  }

  func start(_ mode: AppLaunchMode, launchedBy origin: LaunchOrigin, loginItem: LoginItem?) {
    window.isScreenOpen = false
    window.wasOpened = false
    hideCount = 0
    controller.loginItem = loginItem
    let delegate = AppDelegate(launchMode: mode)
    delegate.windowController = controller
    delegate.hideApp = { [weak self] in self?.hideCount += 1 }
    delegate.startScreen(launchedBy: origin)
    self.delegate = delegate
  }
}

extension FakeLoginItemBackend {
  fileprivate func loginItem(_ channel: OrbePaths.Channel) -> LoginItem {
    LoginItem(backend: self, channel: channel, queue: queue)
  }
}
