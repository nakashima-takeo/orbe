import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension RowListTests {
  func testAPressBeforeTheListReloadsIsPassedWithTheRowsItShows() {
    let hosted = host()
    hosted.source.version = 1
    press(hosted, at: NSPoint(x: 190, y: 50))
    XCTAssertEqual(hosted.source.clicks, ["press 2 0"])
    XCTAssertEqual(hosted.source.pressedVersions, [0], "描いている組")
  }

  func testDoubleClickOnGroundDoesNotTriggerControlRevealedByFirstClick() {
    let hosted = host(rowCount: 4)
    hosted.source.revealsControlOnSelect = true
    hosted.rows.update(rowsVersion: 1, selection: nil, emoji: nil, wantsFocus: false)
    let groundSpot = NSPoint(x: 40, y: 1.5 * rowHeight)
    let revealSpot = NSPoint(x: 155, y: 1.5 * rowHeight)
    let visibleSpot = NSPoint(x: 190, y: 1.5 * rowHeight)
    let nextRowRevealSpot = NSPoint(x: 155, y: 2.5 * rowHeight)

    press(hosted, at: revealSpot, clickCount: 1)
    hosted.rows.update(rowsVersion: 1, selection: 1, emoji: nil, wantsFocus: false)
    press(hosted, at: revealSpot, clickCount: 2)
    XCTAssertEqual(hosted.source.clicks, ["click 1"], "1 クリック目で現れた部品を誤発火しない")

    press(hosted, at: groundSpot, clickCount: 1)
    press(hosted, at: groundSpot, clickCount: 2)
    XCTAssertEqual(hosted.source.clicks.suffix(2), ["click 1", "double 1"], "地どうしのダブルクリックは維持")

    let inactive = host(rowCount: 4)
    inactive.source.revealsControlOnSelect = true
    inactive.rows.update(rowsVersion: 1, selection: 1, emoji: nil, wantsFocus: false)
    press(inactive, at: revealSpot, clickCount: 2)
    press(inactive, at: visibleSpot, clickCount: 2)
    XCTAssertEqual(inactive.source.clicks, [], "非アクティブ窓からの直接ダブルクリックで部品が発火しない")

    hosted.rows.update(rowsVersion: 2, selection: nil, emoji: nil, wantsFocus: false)
    let beforeReload = hosted.source.clicks.count
    press(hosted, at: revealSpot, clickCount: 1)
    hosted.rows.update(rowsVersion: 3, selection: 1, emoji: nil, wantsFocus: false)
    press(hosted, at: revealSpot, clickCount: 2)
    XCTAssertEqual(
      Array(hosted.source.clicks.dropFirst(beforeReload)), ["click 1"],
      "reloadRows() を挟んでも新出現部品を誤発火しない")

    hosted.rows.update(rowsVersion: 3, selection: 2, emoji: nil, wantsFocus: false)
    let beforeDrift = hosted.source.clicks.count
    press(hosted, at: revealSpot, clickCount: 1)
    press(hosted, at: nextRowRevealSpot, clickCount: 2)
    XCTAssertEqual(
      Array(hosted.source.clicks.dropFirst(beforeDrift)), ["click 1"],
      "隣接行の部品へずれた 2 クリック目で誤発火しない")
  }

  func testMultiClickControlContinuesAcrossReloadAndResetsOnExitOrOtherInput() {
    let hosted = host(rowCount: 4)
    hosted.source.revealsControlOnSelect = true
    hosted.rows.update(rowsVersion: 1, selection: 1, emoji: nil, wantsFocus: false)
    let groundSpot = NSPoint(x: 40, y: 1.5 * rowHeight)
    let revealSpot = NSPoint(x: 155, y: 1.5 * rowHeight)
    let visibleSpot = NSPoint(x: 190, y: 1.5 * rowHeight)
    let outsideRowsSpot = NSPoint(x: 40, y: 4.5 * rowHeight)

    press(hosted, at: visibleSpot, clickCount: 1)
    hosted.rows.update(rowsVersion: 2, selection: 1, emoji: nil, wantsFocus: false)
    press(hosted, at: visibleSpot, clickCount: 2)
    press(hosted, at: revealSpot, clickCount: 3)
    press(hosted, at: groundSpot, clickCount: 4)
    XCTAssertEqual(
      hosted.source.clicks, ["press 1 0", "press 1 0"],
      "同一部品の連打は reloadRows() 後も続き、別部品・地へのずれは何もしない")

    hosted.source.disabledRows = [1]
    hosted.rows.update(rowsVersion: 3, selection: 1, emoji: nil, wantsFocus: false)
    let beforeDisabled = hosted.source.clicks.count
    press(hosted, at: visibleSpot, clickCount: 1)
    press(hosted, at: visibleSpot, clickCount: 2)
    press(hosted, at: groundSpot, clickCount: 3)
    XCTAssertEqual(
      Array(hosted.source.clicks.dropFirst(beforeDisabled)), [],
      "押せない部品上の連続押下で何も発火しない")
    hosted.source.disabledRows = []
    hosted.rows.update(rowsVersion: 4, selection: 1, emoji: nil, wantsFocus: false)

    let resets: [(String, () -> Void)] = [
      ("ポインタ退出", { hosted.list.pointerMoved(inside: false) }),
      ("キー入力", { hosted.list.keyDown(with: self.key(.downArrow)) }),
      ("行外クリック", { self.press(hosted, at: outsideRowsSpot, clickCount: 1) }),
      (
        "窓の付け替え",
        {
          hosted.window.contentView = nil
          hosted.window.contentView = hosted.rows
          hosted.rows.layoutSubtreeIfNeeded()
        }
      ),
    ]
    for (name, reset) in resets {
      let before = hosted.source.clicks.count
      press(hosted, at: visibleSpot, clickCount: 1)
      reset()
      press(hosted, at: visibleSpot, clickCount: 2)
      XCTAssertEqual(
        Array(hosted.source.clicks.dropFirst(before)), ["press 1 0"],
        "\(name)後は clickCount == 2 で部品を発火しない")
      press(hosted, at: visibleSpot, clickCount: 1)
      XCTAssertEqual(
        Array(hosted.source.clicks.dropFirst(before)), ["press 1 0", "press 1 0"],
        "\(name)後の 1 クリック目からは通常どおり部品を押せる")
    }
  }

  func testThePressedRowStaysUnderThePointerWhileABandAboveComesAndGoes() throws {
    let banded = try hostUnderABand(scrolledBy: 100)
    banded.source.anchor = RowListAnchor(pressed: 10, successor: 11)
    let pressed = try banded.top(10)
    banded.press(at: 210)
    XCTAssertEqual(banded.source.clicks, ["press 10 0"], "前提: 行 10 の部品")

    for isShown in [false, true] {
      banded.band.isShown = isShown
      banded.host.layoutSubtreeIfNeeded()
      XCTAssertEqual(try banded.top(10), pressed, accuracy: 0.5, isShown ? "帯が出る" : "帯が消える")
    }
  }

  func testTheListMakesNoGapAboveWhenItCannotScrollUp() throws {
    let banded = try hostUnderABand(scrolledBy: 0)
    banded.source.anchor = RowListAnchor(pressed: 5, successor: 6)
    let pressed = try banded.top(5)
    banded.press(at: 110)
    banded.band.isShown = false
    banded.host.layoutSubtreeIfNeeded()
    XCTAssertEqual(try banded.top(5), pressed + 28, accuracy: 0.5, "帯のぶん上がる（窓の座標は上が正）")
    XCTAssertEqual(banded.rows.list.visibleRect.minY, 0)
    XCTAssertEqual(banded.rows.list.frame.height, 40 * rowHeight + rowHeight, "上の空きは無い")
  }

  func testWithoutARowToHoldTheListKeepsItsOrigin() {
    let hosted = host(rowCount: 10)
    scroll(hosted, by: 40)
    hosted.source.anchor = RowListAnchor(pressed: 4, successor: nil)
    press(hosted, at: NSPoint(x: 190, y: 85))
    hosted.source.rowCount = 4
    hosted.rows.update(rowsVersion: 1, selection: nil, emoji: nil, wantsFocus: false)
    XCTAssertEqual(hosted.list.visibleRect.minY, 40, "原点を保つ")
    XCTAssertEqual(hosted.list.frame.height, 40 + 100, "下の空きで収める")
  }

  func testTheTemporaryGapGoesAwayWhenTheListIsMoved() {
    let triggers: [(String, (Hosted) -> Void)] = [
      ("キー", { $0.list.keyDown(with: self.key(.downArrow)) }),
      (
        "ホイール",
        { hosted in
          let wheel = CGEvent(
            scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1, wheel1: -1,
            wheel2: 0,
            wheel3: 0)!
          hosted.rows.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        }
      ),
      (
        "つまみ",
        { hosted in
          let thumb = hosted.rows.scrollbar
          let height = hosted.list.frame.height
          let grab = thumb.centerInWindow
          let horizontal = NSPoint(x: grab.x - 8, y: grab.y)
          let down = NSPoint(x: horizontal.x, y: horizontal.y - 8)
          thumb.mouseDown(with: .mouse(.leftMouseDown, at: grab, in: hosted.window))
          thumb.mouseDragged(with: .mouse(.leftMouseDragged, at: horizontal, in: hosted.window))
          XCTAssertEqual(hosted.list.frame.height, height, "水平方向のドラッグでは一時的な空きを維持")
          thumb.mouseDragged(with: .mouse(.leftMouseDragged, at: down, in: hosted.window))
          thumb.mouseUp(with: .mouse(.leftMouseUp, at: down, in: hosted.window))
        }
      ),
      (
        "列の外への移動",
        { hosted in
          hosted.rows.mouseMoved(
            with: .mouse(.mouseMoved, at: NSPoint(x: 100, y: 300), in: hosted.window))
        }
      ),
      ("選択を見せる", { $0.rows.update(rowsVersion: 1, selection: 3, emoji: nil, wantsFocus: false) }),
    ]
    for (name, move) in triggers {
      let hosted = hostWithABottomGap()
      move(hosted)
      XCTAssertEqual(hosted.list.frame.height, 9 * rowHeight + rowHeight, name)
    }
  }

  func testRevealVersionSeparatesSelectionUpdatesFromScrolling() {
    let hosted = host()
    let list = hosted.list
    hosted.rows.update(
      rowsVersion: 0, selection: 50, revealVersion: 0, emoji: nil, wantsFocus: false)
    XCTAssertEqual(list.selectedRow, 50)
    XCTAssertEqual(list.visibleRect.maxY, 51 * rowHeight, accuracy: 0.5, "初回の版で選択を見せる")

    hosted.rows.update(
      rowsVersion: 0, selection: 2, revealVersion: 0, emoji: nil, wantsFocus: false)
    XCTAssertEqual(list.selectedRow, 2, "選択自体は追従する")
    XCTAssertEqual(list.visibleRect.maxY, 51 * rowHeight, accuracy: 0.5, "同じ版では送らない")

    hosted.rows.update(
      rowsVersion: 0, selection: 2, revealVersion: 1, emoji: nil, wantsFocus: false)
    XCTAssertEqual(list.visibleRect.minY, 2 * rowHeight, accuracy: 0.5, "版進行で同一選択も再スクロール")

    scroll(hosted, by: 400)
    XCTAssertGreaterThan(list.visibleRect.minY, 10 * rowHeight, "前提: 行 2 が画面外")
    hosted.rows.update(
      rowsVersion: 0, selection: 2, revealVersion: 2, emoji: nil, wantsFocus: false)
    XCTAssertEqual(list.visibleRect.minY, 2 * rowHeight, accuracy: 0.5, "手動スクロール後も版進行で戻る")

    let unsized = RowList(source: Source(), rowHeight: rowHeight)
    unsized.update(rowsVersion: 0, selection: 50, revealVersion: 1, emoji: nil, wantsFocus: false)
    unsized.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
    unsized.tile()
    XCTAssertEqual(unsized.list.visibleRect.maxY, 51 * rowHeight, accuracy: 0.5, "大きさが付いてから送る")
  }

  func testRevealVersionKeepsAnchorGapUntilVersionAdvances() {
    let hosted = hostWithABottomGap()
    let list = hosted.list
    hosted.rows.update(
      rowsVersion: 1, selection: nil, revealVersion: 0, emoji: nil, wantsFocus: false)
    hosted.rows.update(
      rowsVersion: 1, selection: 3, revealVersion: 0, emoji: nil, wantsFocus: false)
    XCTAssertEqual(list.selectedRow, 3, "選択は移る")
    XCTAssertEqual(list.visibleRect.minY, 120, "同じ版ではスクロールしない")
    XCTAssertEqual(list.frame.height, 9 * rowHeight + rowHeight + 20, "同じ版では錨の一時の空きを保つ")

    hosted.rows.update(
      rowsVersion: 1, selection: 3, revealVersion: 1, emoji: nil, wantsFocus: false)
    XCTAssertEqual(list.visibleRect.minY, 3 * rowHeight, accuracy: 0.5, "版進行で行 3 へ送る")
    XCTAssertEqual(list.frame.height, 9 * rowHeight + rowHeight, "版進行で一時の空きを外す")
  }

  private func hostWithABottomGap() -> Hosted {
    let hosted = host(rowCount: 10)
    let list = hosted.list
    scroll(hosted, by: 120)
    hosted.source.anchor = RowListAnchor(pressed: 8, successor: 9)
    press(hosted, at: NSPoint(x: 190, y: 165))
    hosted.source.rowCount = 9
    hosted.rows.update(rowsVersion: 1, selection: nil, emoji: nil, wantsFocus: false)
    XCTAssertEqual(list.visibleRect.minY, 120, "前提: 行 8 を留めている")
    XCTAssertEqual(list.frame.height, 9 * rowHeight + rowHeight + 20, "前提: 下に 20 の空き")
    return hosted
  }

  struct Banded {
    let source: Source
    let rows: RowList<Source>
    let band: Band
    let host: NSView
    let window: NSWindow

    @MainActor func top(_ row: Int) throws -> CGFloat {
      let list = rows.list
      let slot = try XCTUnwrap(
        list.subviews.compactMap { $0 as? Row }.first { $0.row == row && !$0.isHidden },
        "行 \(row) が見えている")
      return list.convert(NSPoint(x: 0, y: slot.frame.minY), to: nil).y
    }

    @MainActor func press(at y: CGFloat) {
      let list = rows.list
      list.mouseDown(
        with: .mouse(.leftMouseDown, at: list.convert(NSPoint(x: 190, y: y), to: nil), in: window))
    }
  }

  private func hostUnderABand(scrolledBy offset: CGFloat) throws -> Banded {
    let source = Source()
    source.rowCount = 40
    let rows = RowList(source: source, rowHeight: rowHeight)
    let band = Band()
    band.isShown = true
    let host = NSHostingView(rootView: BandOverList(band: band, rows: rows))
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    holdUntilTestEnds(window)
    let clip = rows.contentView
    clip.scroll(to: NSPoint(x: 0, y: offset))
    rows.reflectScrolledClipView(clip)
    return Banded(source: source, rows: rows, band: band, host: host, window: window)
  }

  final class Band: ObservableObject {
    @Published var isShown = false
  }

  struct BandOverList: View {
    @ObservedObject var band: Band
    let rows: RowList<Source>

    var body: some View {
      VStack(spacing: 0) {
        if band.isShown { Color.clear.frame(height: 28) }
        RowListHost(list: rows, rowsVersion: 0, selection: nil, emoji: nil, wantsFocus: false)
      }
    }
  }
}
