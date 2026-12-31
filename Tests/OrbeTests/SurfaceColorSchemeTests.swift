import AppKit
import OrbeTerminalCore
import OrbeTestSupport
import XCTest

@testable import Orbe

final class SurfaceColorSchemeTests: OrbeTestCase {
  private static let light = "\u{1b}[?997;2n"
  private static let dark = "\u{1b}[?997;1n"

  func testATerminalOutsideTheWindowIsToldOnlyTheNewColorScheme() throws {
    try useThemes()
    let application = NSApplication.shared
    let appearance = application.appearance
    addTeardownBlock { application.appearance = appearance }
    application.appearance = NSAppearance(named: .aqua)
    _ = Ghostty.shared.hostSettings
    let (screen, host) = connectedPair()
    let connected = connectedScreen(screen)
    try connected.startSurface()
    connected.open(TerminalID(1))
    host.send(.attached, .state(.blank), .screenEnd, .output(Array("\u{1b}[?2031hready".utf8)))
    connected.waitForText("ready")

    application.appearance = NSAppearance(named: .darkAqua)

    pumpMain(
      until: { host.input.contains(Self.dark) }, "新しい明暗が届かない: \(host.input.debugDescription)")
    XCTAssertFalse(host.input.contains(Self.light), "前の明暗を知らせている")
  }

  // 明暗で分かれたテーマが無いと、surface は明暗を区別しない。
  private func useThemes() throws {
    let paths = try ["ffffff", "000000"].map { background in
      let theme = TestScratch.caseDir.appendingPathComponent("theme-\(background)")
      try "background = \(background)\n".write(to: theme, atomically: true, encoding: .utf8)
      return theme.path
    }
    try useUserConfig("theme = light:\(paths[0]),dark:\(paths[1])\n")
  }
}
