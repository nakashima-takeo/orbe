import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class EditorItemListTests: OrbeTestCase {
  final class Rows: EditorItemListRows {
    let count: Int
    let headings: Set<Int>
    private(set) var reads = 0

    init(count: Int, headings: Set<Int> = [0]) {
      self.count = count
      self.headings = headings
    }

    func row(at index: Int) -> EditorItemListRow {
      reads += 1
      if headings.contains(index) { return .heading(title: "h", count: count, key: nil) }
      return .file(.init(name: "r\(index)", directory: ""))
    }

    func id(at index: Int) -> AnyHashable? { headings.contains(index) ? nil : AnyHashable(index) }

    func index(of id: AnyHashable) -> Int? {
      guard let index = id.base as? Int, index < count, !headings.contains(index) else {
        return nil
      }
      return index
    }
  }

  final class Owner: EditorItemListOwner {
    var rows: Rows
    var initial: AnyHashable?
    var outcome = EditorItemListOutcome.close
    private(set) var commits: [AnyHashable] = []
    private(set) var presses: [AnyHashable] = []
    var hasDetail = true

    init(rows: Rows, initial: AnyHashable? = 2) {
      self.rows = rows
      self.initial = initial
    }

    func itemListContent() -> EditorItemListContent {
      EditorItemListContent(rows: rows, initialSelection: initial, hints: [])
    }

    func itemListDetail(of id: AnyHashable) -> EditorItemListContent? {
      guard hasDetail, rows.index(of: id) != nil else { return nil }
      return EditorItemListContent(rows: Detail(), initialSelection: "a", hints: [])
    }

    func itemListCommit(_ id: AnyHashable) -> EditorItemListOutcome {
      commits.append(id)
      return outcome
    }

    func itemListPress(_ id: AnyHashable) {
      presses.append(id)
    }
  }

  struct Detail: EditorItemListRows {
    let count = 3
    func row(at index: Int) -> EditorItemListRow { index == 0 ? .action("head") : .action("op") }
    func id(at index: Int) -> AnyHashable? { [nil, "a", "b"][index] }
    func index(of id: AnyHashable) -> Int? { ["a": 1, "b": 2][id.base as? String ?? ""] }
  }

  struct Hosted {
    let tab: WorkspaceTab
    let pane: EditorPaneView
    let window: NSWindow
    let document: EditorDocument
    var itemList: EditorItemList { pane.itemList }
  }

  func host() throws -> Hosted {
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let window = hostEditor(tab, width: 900, height: 600)
    let document = try tab.group.editor.open(try caseFile("a.txt", "a"), as: .pinned)
    window.makeFirstResponder(document.surface.placeView)
    return Hosted(tab: tab, pane: tab.group.view.editor, window: window, document: document)
  }

  private func key(_ hosted: Hosted, _ action: RowListKey.Action) {
    hosted.itemList.perform(action)
  }

  func testKeysMoveAmongSelectableRowsAndEnterCommits() throws {
    let hosted = try host()
    let owner = Owner(rows: Rows(count: 5, headings: [0, 3]))
    hosted.itemList.open(owner)
    XCTAssertTrue(hosted.pane.focusIsInItemList, "開くと行の列がフォーカスを持つ")
    XCTAssertFalse(hosted.pane.itemListHost.isHidden)
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(2))

    key(hosted, .down)
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(4), "見出しを飛ばす")
    key(hosted, .down)
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(4), "下の端で止まる")
    key(hosted, .up)
    key(hosted, .up)
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(1))
    key(hosted, .up)
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(1), "上の端（見出しの手前）で止まる")
    XCTAssertEqual(hosted.itemList.list.list.selectedRow, 1, "選択は行の列へ写る")

    key(hosted, .enter)
    XCTAssertEqual(owner.commits, [AnyHashable(1)])
    XCTAssertFalse(hosted.itemList.isOpen)
    XCTAssertTrue(hosted.window.firstResponder === hosted.document.surface.placeView, "本文へ戻る")
    XCTAssertTrue(hosted.pane.itemListHost.isHidden)
  }

  func testRightEntersTheDetailAndLeftOrBackReturns() throws {
    let hosted = try host()
    let owner = Owner(rows: Rows(count: 6))
    hosted.itemList.open(owner)
    key(hosted, .down)
    key(hosted, .right)
    XCTAssertEqual(hosted.itemList.detail?.id, AnyHashable(3))
    XCTAssertEqual(hosted.itemList.selection, AnyHashable("a"), "詳細の開いたときに選ぶ行")
    key(hosted, .down)
    XCTAssertEqual(hosted.itemList.selection, AnyHashable("b"))
    key(hosted, .left)
    XCTAssertNil(hosted.itemList.detail)
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(3), "詳細に入っていた行")

    key(hosted, .right)
    owner.outcome = .back
    key(hosted, .enter)
    XCTAssertEqual(owner.commits, [AnyHashable("a")])
    XCTAssertTrue(hosted.itemList.isOpen, "一覧へ戻り、開いたまま")
    XCTAssertNil(hosted.itemList.detail)
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(3))

    owner.hasDetail = false
    key(hosted, .right)
    XCTAssertNil(hosted.itemList.detail, "詳細を作れなければ入らない")
  }

  func testTheSelectionSurvivesContentChanges() throws {
    let hosted = try host()
    let owner = Owner(rows: Rows(count: 6))
    hosted.itemList.open(owner)
    let height = hosted.pane.itemListRect.height
    key(hosted, .down)
    key(hosted, .down)
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(4))

    owner.rows = Rows(count: 6, headings: [0, 4])
    hosted.itemList.contentDidChange()
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(5), "無くなれば同じ位置の選べる行（下へ）")
    owner.rows = Rows(count: 5)
    hosted.itemList.contentDidChange()
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(4), "下に無ければ上へ")
    hosted.pane.layoutSubtreeIfNeeded()
    XCTAssertEqual(
      hosted.pane.itemListRect.height, height - Theme.Layout.editorItemListRow, "高さは行の数に合う")

    key(hosted, .right)
    XCTAssertNotNil(hosted.itemList.detail)
    owner.hasDetail = false
    hosted.itemList.contentDidChange()
    XCTAssertNil(hosted.itemList.detail, "詳細を作れなくなれば一覧へ戻る")
    XCTAssertEqual(hosted.itemList.selection, AnyHashable(4))
  }

  func testAnEmptyItemListDoesNotOpenAndClosesWhenEmptied() throws {
    let hosted = try host()
    let owner = Owner(rows: Rows(count: 0), initial: nil)
    hosted.itemList.open(owner)
    XCTAssertFalse(hosted.itemList.isOpen, "0 行では開かない")

    owner.rows = Rows(count: 3)
    owner.initial = 1
    hosted.itemList.open(owner)
    XCTAssertTrue(hosted.itemList.isOpen)

    owner.rows = Rows(count: 0)
    hosted.itemList.contentDidChange()
    XCTAssertFalse(hosted.itemList.isOpen, "開いている間に 0 行になったら閉じる")
  }

  func testEscapeReturnsTheFocusAndLeavingKeepsItWhereItWent() throws {
    let hosted = try host()
    hosted.itemList.open(Owner(rows: Rows(count: 4)))
    key(hosted, .escape)
    XCTAssertFalse(hosted.itemList.isOpen)
    XCTAssertTrue(hosted.window.firstResponder === hosted.document.surface.placeView)

    let outsider = NSTextField(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
    hosted.tab.group.view.addSubview(outsider)
    hosted.itemList.open(Owner(rows: Rows(count: 4)))
    XCTAssertTrue(hosted.window.makeFirstResponder(outsider))
    XCTAssertFalse(hosted.itemList.isOpen, "フォーカスが外へ移れば閉じる")
    let responder = try XCTUnwrap(hosted.window.firstResponder as? NSView)
    XCTAssertTrue(responder.isDescendant(of: outsider) || responder === outsider, "移った先に残る")
    nextTurn()
    XCTAssertTrue(hosted.itemList.list.isHidden, "行の列は次のターンに隠れる")
  }

  func testAPressOutsideClosesUnlessItIsOnTheListOrWhilePeeking() throws {
    let hosted = try host()
    hosted.itemList.open(Owner(rows: Rows(count: 4)))
    let pane = hosted.pane
    let inside = pane.convert(
      NSPoint(x: pane.itemListRect.midX, y: pane.itemListRect.maxY - 4), to: nil)
    pane.pressWillArrive(.mouse(.leftMouseDown, at: inside, in: hosted.window))
    XCTAssertTrue(hosted.itemList.isOpen, "器の上（下の案内）の押下では閉じない")

    let outside = pane.convert(NSPoint(x: pane.bounds.maxX - 20, y: pane.bounds.maxY - 20), to: nil)
    pane.isPeeking = true
    pane.pressWillArrive(.mouse(.leftMouseDown, at: outside, in: hosted.window))
    XCTAssertTrue(hosted.itemList.isOpen, "透かしている間は閉じない")
    pane.isPeeking = false
    pane.pressWillArrive(.mouse(.leftMouseDown, at: outside, in: hosted.window))
    XCTAssertFalse(hosted.itemList.isOpen)
    XCTAssertTrue(hosted.window.firstResponder === hosted.document.surface.placeView)
  }

  func testAPressOnItemButtonCoveredByOverlayClosesTheItemList() throws {
    let hosted = try host()
    let pane = hosted.pane
    pane.layoutSubtreeIfNeeded()
    let bar = pane.barHost.frame
    let button = CGRect(x: bar.midX - 60, y: bar.midY - 10, width: 120, height: 20)
    pane.shell.itemButtonFrameDidChange(button)
    hosted.itemList.open(Owner(rows: Rows(count: 4)))
    let buttonPoint = pane.convert(NSPoint(x: button.midX, y: button.midY), to: nil)

    pane.pressWillArrive(.mouse(.leftMouseDown, at: buttonPoint, in: hosted.window))
    XCTAssertTrue(hosted.itemList.isOpen, "上バーの項目ボタン露出時の押下では閉じない")

    let overlay = NSView(frame: hosted.window.contentView?.bounds ?? .zero)
    hosted.window.contentView?.addSubview(overlay)
    pane.pressWillArrive(.mouse(.leftMouseDown, at: buttonPoint, in: hosted.window))
    XCTAssertFalse(hosted.itemList.isOpen, "前面オーバーレイに覆われた項目ボタン座標の押下は閉じる")
    XCTAssertTrue(hosted.window.firstResponder === hosted.document.surface.placeView)
  }

  func testOpeningAndMovingReadOnlyTheVisibleRows() throws {
    let hosted = try host()
    func reads(_ count: Int) -> (open: Int, move: Int) {
      let rows = Rows(count: count)
      hosted.itemList.open(Owner(rows: rows, initial: count / 2))
      let opened = rows.reads
      for _ in 0..<20 { key(hosted, .down) }
      hosted.itemList.close(.escape)
      return (opened, rows.reads - opened)
    }
    let small = reads(500)
    let large = reads(50_000)
    let visible = Int(hosted.pane.itemListRect.height / Theme.Layout.editorItemListRow) + 2
    XCTAssertLessThanOrEqual(large.open, small.open + visible, "開く")
    XCTAssertLessThanOrEqual(large.move, small.move + visible, "↑↓")
  }
}
