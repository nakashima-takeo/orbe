import AppKit
import SwiftUI
import XCTest

@testable import Orbe

final class ChromeStatusRowTests: OrbeTestCase {

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  private func rootHost(_ wc: WindowController) throws -> NSView {
    try XCTUnwrap(wc.window.contentView, "SwiftUI ルートの contentView")
  }

  private func findAll<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    var found: [T] = []
    if let v = view as? T { found.append(v) }
    for sub in view.subviews { found += findAll(type, in: sub) }
    return found
  }

  func testTitlebarIsNotShown() {
    let wc = WindowController(terminals: TabTerminalsFake())
    XCTAssertEqual(wc.window.titleVisibility, .hidden, "タイトル文字列は描画されない")
    XCTAssertTrue(wc.window.titlebarAppearsTransparent, "タイトルバー背景は透明")
    XCTAssertTrue(
      wc.window.styleMask.contains(.fullSizeContentView),
      "コンテンツがタイトルバー領域まで広がる（専用のタイトルバー帯が無い）")
    let frame = wc.window.frame
    let content = wc.window.contentRect(forFrameRect: frame)
    XCTAssertEqual(content, frame, "フレーム全体がコンテンツ領域＝タイトルバー帯ゼロ")
  }

  func testChromeRowIsVisibleEvenWithSingleTab() throws {
    let wc = WindowController(terminals: TabTerminalsFake())
    let host = try rootHost(wc)
    host.layoutSubtreeIfNeeded()

    let surface = try XCTUnwrap(findAll(SurfaceView.self, in: host).first, "アクティブタブの surface")
    let surfaceInHost = surface.convert(surface.bounds, to: host)
    let contentTop = Chrome.barHeight
    let expectedTop = host.isFlipped ? contentTop : host.bounds.height - contentTop
    let surfaceTop = host.isFlipped ? surfaceInHost.minY : surfaceInHost.maxY
    XCTAssertEqual(surfaceTop, expectedTop, accuracy: 1, "本文は chrome の真下から始まる＝chrome は常時占有")

    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.strip.count, 1, "タブ 1 枚でもタブが 1 つ見える")
  }

  func testWorkspaceNameTabsAndCwdCohabitTheRow() throws {
    let wc = WindowController(terminals: TabTerminalsFake())
    _ = try rootHost(wc)

    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.workspace, "default", "workspace 名が chrome に出る")

    try XCTUnwrap(wc.activeTab).report(.pwd("/private/var/orbe-cwd-probe"))
    wc.flushChrome()
    XCTAssertEqual(
      wc.statusModel.location, [.dim("/private/var/orbe-cwd-probe")], "cwd は chrome 行に 1 箇所だけ出る")

    XCTAssertEqual(
      wc.statusModel.strip.titles.first, "/p/v/orbe-cwd-probe",
      "タブタイトルは cwd の派生圧縮名: \(wc.statusModel.strip.titles)")
    XCTAssertNotEqual(
      wc.statusModel.strip.titles.first, wc.statusModel.location.first?.text,
      "タブタイトルは行の実 cwd フルパスとは別表現")
  }

  func testTheRowFollowsTheConversationNameOfATab() throws {
    let wc = WindowController(terminals: TabTerminalsFake())
    let tab = try XCTUnwrap(wc.activeTab)
    setReportedState(tab, "working", sessionId: "s-1")
    wc.flushChrome()

    tab.terminalBody!.applySessionTitle(
      .found("会話名"), for: try XCTUnwrap(tab.terminalBody?.agentSlot.identity))
    wc.flushChrome()

    XCTAssertEqual(wc.statusModel.strip.titles, ["会話名"])
  }

  func testRowWorkspaceNameFollowsActiveWorkspace() throws {
    let wc = WindowController(terminals: TabTerminalsFake())
    wc.session.createWorkspace(name: "infra", rootPath: "/tmp/ws-infra")
    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.workspace, "infra", "切替後の workspace 名が chrome に出る")

    wc.session.switchWorkspace(to: 0)
    wc.flushChrome()
    XCTAssertEqual(wc.statusModel.workspace, "default", "戻すと default が chrome に出る")
  }

  func testMixedWorkspaceGlyphsAndRollupGateEachTabIndependently() throws {
    let tab = TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(name: "mixed", rootPath: "/tmp", activeTab: 0, tabs: [tab, tab])
        ]))
    let wc = WindowController(terminals: TabTerminalsFake())
    XCTAssertEqual(wc.current.tabs.map(\.activated), [true, false], "hidden wake の最初の queue 前")
    let live = try XCTUnwrap(wc.current.tabs[0])
    let dormant = try XCTUnwrap(wc.current.tabs[1])
    setReportedState(live, "waiting")
    setReportedState(dormant, "done")

    wc.flushChrome()

    XCTAssertEqual(wc.statusModel.strip.glyphs.count, 2)
    XCTAssertEqual(wc.statusModel.strip.glyphs[0], .waiting)
    XCTAssertNil(wc.statusModel.strip.glyphs[1])
    XCTAssertEqual(wc.statusModel.rollup.map(\.state), ["waiting"])
    XCTAssertEqual(wc.statusModel.rollup.map(\.count), [1])
  }

  private let gap = Chrome.tabGap
  private let trailing = Chrome.tabHeight
  private let minW = Chrome.tabMinWidth

  func cells(_ naturals: [CGFloat]) -> [StatusTabLayout.CellSize] {
    naturals.map { StatusTabLayout.CellSize(natural: $0, floor: minW) }
  }

  private func widths(_ naturals: [CGFloat], available: CGFloat) -> [CGFloat] {
    StatusTabLayout.widths(
      cells(naturals),
      in: StatusTabLayout.Row(
        segments: StatusTabLayout.singletons(count: naturals.count), jobStart: naturals.count,
        plusSegment: nil, worktreeWidth: trailing, available: available))
  }

  func testOverflowShrinksProportionallyAndRedistributes() {
    let naturals: [CGFloat] = [100, 50, 100, 50]
    let available: CGFloat = 260
    let widths = widths(naturals, available: available)
    let room = available - gap * 4 - trailing
    XCTAssertEqual(widths.reduce(0, +), room, accuracy: 0.5, "床に達しない限り合計は room に一致")
    XCTAssertLessThan(widths[1], 50, "短いタブも比例して縮む")
    XCTAssertGreaterThan(widths[0], widths[1], "縮小後も自然幅の大小関係を保つ")
  }

  func testManyTabsShrinkToMinWidth() {
    let naturals = Array(repeating: CGFloat(120), count: 8)
    let widths = widths(naturals, available: 300)
    XCTAssertEqual(widths.count, 8)
    for w in widths {
      XCTAssertGreaterThanOrEqual(w, minW, "最小幅 \(minW) を下回らない")
      XCTAssertLessThan(w, 120, "溢れる時は縮む")
    }
    let total = widths.reduce(0, +) + gap * CGFloat(widths.count) + trailing
    XCTAssertGreaterThan(total, 300, "最小幅でも溢れたら合計 > available ＝横スクロールできる")
  }
}
