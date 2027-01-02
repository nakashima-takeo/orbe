import AppKit
import GhosttyKit
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ViewOnlyClipboardTests: OrbeTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try stageCuratedDefaults()
    try stageViewOnlyConfig()
  }

  func testAViewOnlyScreenNeverWritesToTheClipboard() throws {
    let application = NSApplication.shared
    let appearance = application.appearance
    addTeardownBlock { application.appearance = appearance }
    let screen = screenInWindow()

    XCTAssertEqual(write(to: screen), .denied)
    try useUserConfig("font-size = 13\n")
    XCTAssertEqual(write(to: screen), .denied, "設定の読み直しの後")
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      application.appearance = NSAppearance(named: name)
      XCTAssertEqual(write(to: screen), .denied, "配色の変更の後")
    }

    // 設定を反映する surface のスレッドが遅れても、後の出力を前の設定で処理しない。
    ghostty_surface_flush_input(
      screen.view.surface?.ptr,
      { _ in _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 0.3) }, nil)
    screen.host.send(.grid(.init(columns: 20, rows: 5, isInControl: true, controller: nil)))
    XCTAssertEqual(write(to: screen), .allowed)
    try useUserConfig("clipboard-write = deny\n")
    XCTAssertEqual(write(to: screen), .denied, "利用者の設定")
  }

  func testOutputBeforeTheChangeOfControlIsHandledInThePreviousState() {
    let screen = screenInWindow(isAdditional: false, grid: nil)
    let count = Ghostty.pasteboard.changeCount

    screen.host.send(
      .output(Self.osc52("before")), .grid(ScreenInWindow.grid), .output(Self.osc52("after")),
      .output(Self.kittyWrite("after")))

    pumpMain(until: { Self.writeStatus(screen) != nil }, "書き込みへの応答")
    Ghostty.shared.tick()
    XCTAssertEqual(Self.writeStatus(screen), "EPERM")
    XCTAssertEqual(Ghostty.pasteboard.string(forType: .string), "before")
    XCTAssertEqual(Ghostty.pasteboard.changeCount, count + 1)
  }

  private struct Result: Equatable {
    static let allowed = Result(status: "DONE", writes: 2)
    static let denied = Result(status: "EPERM", writes: 0)

    let status: String?
    let writes: Int
  }

  private func write(to screen: ScreenInWindow) -> Result {
    let count = Ghostty.pasteboard.changeCount
    let answers = Self.writeStatuses(screen).count
    screen.host.send(.output(Self.osc52("first")), .output(Self.kittyWrite("second")))
    pumpMain(until: { Self.writeStatuses(screen).count > answers }, "書き込みへの応答")
    Ghostty.shared.tick()
    return Result(
      status: Self.writeStatus(screen), writes: Ghostty.pasteboard.changeCount - count)
  }

  private static func writeStatus(_ screen: ScreenInWindow) -> String? {
    writeStatuses(screen).last
  }

  private static func writeStatuses(_ screen: ScreenInWindow) -> [String] {
    screen.host.input.components(separatedBy: "\u{1b}]5522;type=write:status=").dropFirst()
      .filter { $0.contains("\u{1b}\\") }.map { $0.components(separatedBy: "\u{1b}\\")[0] }
  }

  private static func osc52(_ text: String) -> [UInt8] {
    Array("\u{1b}]52;c;\(base64(text))\u{7}".utf8)
  }

  private static func kittyWrite(_ text: String) -> [UInt8] {
    let mime = base64("text/plain")
    return Array(
      ("\u{1b}]5522;type=write\u{1b}\\\u{1b}]5522;type=wdata:mime=\(mime);\(base64(text))\u{1b}\\"
        + "\u{1b}]5522;type=wdata\u{1b}\\").utf8)
  }

  private static func base64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
}
