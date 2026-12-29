import AppKit
import OrbeTestSupport
import XCTest

@MainActor
final class ScreenIsolationTests: OrbeTestCase {

  func testAWindowLeftOnADisplayFailsTheTest() throws {
    let display = try XCTUnwrap(NSScreen.screens.first, "前提: ディスプレイが在る")
    expectBreach("窓がディスプレイの範囲と重なって並んだ")
    holdUntilTestEnds(ClaimsShownWindow(on: display))
  }

  func testAWindowOnADisplayWhenTheRunLoopSpinsFailsTheTestEvenIfLoweredByTheEnd() throws {
    let display = try XCTUnwrap(NSScreen.screens.first, "前提: ディスプレイが在る")
    expectBreach("窓がディスプレイの範囲と重なって並んだ")
    var shown = true
    holdUntilTestEnds(ClaimsShownWindow(on: display) { shown })
    pumpMainOnce()
    shown = false
  }

  func testARealSheetFailsTheTest() {
    expectBreach("本物のシートが出た")
    NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: NSWindow())
  }

  func testAChangedActivationPolicyIsRecordedAndRestored() {
    let app = NSApplication.shared
    XCTAssertEqual(app.activationPolicy(), .prohibited, "前提: テストの実行体のポリシーは prohibited")
    let screen = ScreenIsolation()
    // swiftlint:disable:next test_screen_isolation
    app.setActivationPolicy(.accessory)
    var recorded: [String] = []
    screen.finish { recorded.append($0) }
    XCTAssertEqual(recorded.count, 1)
    XCTAssertTrue(recorded.first?.contains("アクティベーションポリシーが変わった") == true)
    XCTAssertEqual(app.activationPolicy(), .prohibited, "戻った")
  }

  func testAWindowLeftOnADisplayIsRecordedAndOrderedOut() throws {
    let display = try XCTUnwrap(NSScreen.screens.first, "前提: ディスプレイが在る")
    let screen = ScreenIsolation()
    let window = ClaimsShownWindow(on: display)
    var recorded: [String] = []
    screen.finish { recorded.append($0) }
    XCTAssertEqual(recorded.count, 1)
    XCTAssertTrue(recorded.first?.contains("窓がディスプレイの範囲と重なって並んだ") == true)
    XCTAssertFalse(window.isShownOnADisplay, "下ろされた")
  }

  private func expectBreach(_ phrase: String) {
    let options = XCTExpectedFailure.Options()
    options.issueMatcher = { $0.compactDescription.contains(phrase) }
    XCTExpectFailure("画面と前面の隔離が、このテストを落とす", options: options)
  }
}

private final class ClaimsShownWindow: NSWindow {
  private let isShown: () -> Bool
  private var isOrderedOut = false

  init(on display: NSScreen, while isShown: @escaping () -> Bool = { true }) {
    self.isShown = isShown
    super.init(
      contentRect: NSRect(x: display.frame.midX, y: display.frame.midY, width: 200, height: 100),
      styleMask: [.borderless], backing: .buffered, defer: true)
    isReleasedWhenClosed = false
  }

  override var isVisible: Bool { !isOrderedOut && isShown() }

  override func orderOut(_ sender: Any?) {
    isOrderedOut = true
    super.orderOut(sender)
  }
}
