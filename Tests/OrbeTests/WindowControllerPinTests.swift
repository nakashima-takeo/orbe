import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 主窓の最前面固定（⌘⇧P）を、窓のレベルと、固定中だけ付く装飾（窓の縁と、外側の光）で確かめる。
///
/// 壊れると何が起きるか。固定したのに他のアプリの裏へ回るか、解いたのに手前に残り続ける。確認の警告が主窓の裏に隠れ、アプリが
/// 固まったように見える。固定中だけフルスクリーンに入れなくなる。フルスクリーンの後に ⌘⇧P が効かなくなり、再起動するまで
/// 固定を変えられない。光が窓からずれて残るか、透過した窓の本文に紫がにじむ。
///
/// 重要: 実 NSWindow に WindowController を接続するため **libghostty ランタイムを起動する**（GhosttyKit 必須）。
final class WindowControllerPinTests: OrbeTestCase {

  /// タブが無くても、⌘⇧P で主窓が他のアプリの窓より手前に固定され、もう一度押すと通常の重なり順に戻る。アプリモーダルの警告は、
  /// 固定した主窓よりさらに手前に出る。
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

  /// 固定している間も、主窓はフルスクリーンに入れる。macOS は、レベルを上げただけの窓を補助の窓とみなし、フルスクリーンに
  /// 入れなくする。入れるかどうかは、AppKit がメニューの「フルスクリーンにする」を有効にするかで見る。
  func testPinnedWindowCanStillEnterFullScreen() throws {
    let wc = try launchWithoutTabs(in: OrbeWindowFake())
    XCTAssertTrue(pressPinKey(wc))

    let enterFullScreen = NSMenuItem(
      title: "", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "")
    XCTAssertTrue(wc.window.validateMenuItem(enterFullScreen))
  }

  /// フルスクリーンへ入り始めると固定が止まり（通常のレベル・装飾なし・⌘⇧P は無効）、出終わると固定へ戻る。入り損ねたときも
  /// 同じく戻り、⌘⇧P で解ける。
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

  /// 固定中の光は、主窓の四辺のすぐ外側に出て、主窓に重なる部分では完全に透明になる。主窓の位置と大きさを変えると、その場で
  /// 追従する。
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
        /// 辺の中点から、外向きに `distance` だけ離れた点。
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

  // MARK: - 補助

  /// タブの無い workspace で起動した主窓。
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

  /// 固定が窓にどう現れているか。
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

  /// 窓の中身を実際に描き、画面座標の点の不透明度を読む関数を返す。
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

/// 画面に出ていると答える窓。実際には表示せず、画面の外の座標へ置く。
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
