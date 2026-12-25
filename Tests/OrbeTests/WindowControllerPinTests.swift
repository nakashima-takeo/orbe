import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerPinTests: OrbeTestCase {

  func testCommandShiftPKeepsTheWindowInFrontUntilPressedAgain() throws {
    let wc = try launchWithoutTabs(in: OrbeWindowFake())
    XCTAssertNil(wc.activeTab, "前提: タブが無い")

    XCTAssertTrue(pressPinKey(wc), "⌘⇧P を chrome が処理する")

    XCTAssertGreaterThan(
      wc.window.level.rawValue, NSWindow.Level.normal.rawValue, "他のアプリの窓より手前")
    XCTAssertLessThan(
      wc.window.level.rawValue, NSWindow.Level.modalPanel.rawValue, "アプリモーダルの警告より奥")
    XCTAssertTrue(wc.model.windowPinShown, "固定中の縁が付く")

    XCTAssertTrue(pressPinKey(wc))

    XCTAssertEqual(wc.window.level, .normal, "通常の重なり順に戻る")
    XCTAssertFalse(wc.model.windowPinShown, "縁が消える")
  }

  func testPinnedWindowCanStillEnterFullScreen() throws {
    let wc = try launchWithoutTabs(in: OrbeWindowFake())
    XCTAssertTrue(pressPinKey(wc))

    let enterFullScreen = NSMenuItem(
      title: "", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "")
    XCTAssertTrue(wc.window.validateMenuItem(enterFullScreen))
  }

  func testFullScreenSuspendsThePinUntilItEndsOrFailsToStart() throws {
    let window = ShownWindowFake()
    let wc = try launchWithoutTabs(in: window)
    window.showOffscreen()
    XCTAssertTrue(pressPinKey(wc))
    XCTAssertEqual(pinPresentation(wc), .pinned, "前提: 固定している")

    let endings: [(name: String, end: () -> Void)] = [
      (
        "出終わる",
        {
          NotificationCenter.default.post(
            name: NSWindow.didExitFullScreenNotification, object: window)
        }
      ),
      ("入り損ねる", { window.delegate?.windowDidFailToEnterFullScreen?(window) }),
    ]
    for ending in endings {
      NotificationCenter.default.post(
        name: NSWindow.willEnterFullScreenNotification, object: window)
      XCTAssertEqual(pinPresentation(wc), .plain, "\(ending.name)前: 固定が止まる")
      _ = pressPinKey(wc)

      ending.end()

      XCTAssertEqual(pinPresentation(wc), .pinned, "\(ending.name)と、⌘⇧P を押していても固定へ戻る")
    }

    XCTAssertTrue(pressPinKey(wc))
    XCTAssertEqual(pinPresentation(wc), .plain, "フルスクリーンの後も ⌘⇧P で解ける")
  }

  func testLightSurroundsTheWindowWithoutReachingIntoItAndFollowsItsFrame() throws {
    let window = ShownWindowFake()
    let wc = try launchWithoutTabs(in: window)
    window.showOffscreen()
    XCTAssertTrue(pressPinKey(wc))
    let light = try XCTUnwrap(window.childWindows?.first, "固定中は、光の窓が主窓に付く")

    for (dx, size) in [
      (0, NSSize(width: 800, height: 500)), (300, NSSize(width: 1200, height: 760)),
    ] {
      let origin = NSPoint(x: Self.offscreenOrigin.x + CGFloat(dx), y: Self.offscreenOrigin.y)
      window.setFrame(NSRect(origin: origin, size: size), display: false)

      let opacity = try drawnOpacity(of: light)
      let frame = window.frame
      XCTAssertEqual(opacity(NSPoint(x: frame.midX, y: frame.midY)), 0, "\(size): 主窓の中央は透明")
      for (edge, outward) in outwardDirections {
        func point(_ distance: CGFloat) -> NSPoint {
          NSPoint(
            x: frame.midX + outward.dx * (frame.width / 2 + distance),
            y: frame.midY + outward.dy * (frame.height / 2 + distance))
        }
        XCTAssertEqual(opacity(point(-1)), 0, "\(size): \(edge)のすぐ内側は透明")
        XCTAssertGreaterThan(opacity(point(1)), 0, "\(size): \(edge)のすぐ外側に光が出る")
      }
    }
  }

  private func launchWithoutTabs(in window: OrbeWindow) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    return WindowController(window: holdUntilTestEnds(window))
  }

  private func pressPinKey(_ wc: WindowController) -> Bool {
    wc.window.performKeyEquivalent(with: .key("P", [.command, .shift]))
  }

  private struct PinPresentation: Equatable {
    var isInFront: Bool
    var hasBorder: Bool
    var hasLight: Bool

    static let pinned = PinPresentation(isInFront: true, hasBorder: true, hasLight: true)
    static let plain = PinPresentation(isInFront: false, hasBorder: false, hasLight: false)
  }

  private func pinPresentation(_ wc: WindowController) -> PinPresentation {
    PinPresentation(
      isInFront: wc.window.level.rawValue > NSWindow.Level.normal.rawValue,
      hasBorder: wc.model.windowPinShown,
      hasLight: wc.window.childWindows?.isEmpty == false)
  }

  private let outwardDirections: KeyValuePairs = [
    "左辺": CGVector(dx: -1, dy: 0), "右辺": CGVector(dx: 1, dy: 0),
    "上辺": CGVector(dx: 0, dy: 1), "下辺": CGVector(dx: 0, dy: -1),
  ]

  private func drawnOpacity(of window: NSWindow) throws -> (NSPoint) -> CGFloat {
    let view = try XCTUnwrap(window.contentView)
    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
    return { point in
      let local = window.convertPoint(fromScreen: point)
      let color = bitmap.colorAt(
        x: Int(local.x * scale), y: Int((view.bounds.height - local.y) * scale))
      return color?.alphaComponent ?? -1
    }
  }
}

private final class ShownWindowFake: OrbeWindowFake {
  private var isShown = false

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.borderless],
      backing: .buffered, defer: false)
  }

  override var isVisible: Bool { isShown }

  func showOffscreen() {
    setFrameOrigin(OrbeTestCase.offscreenOrigin)
    isShown = true
  }
}
