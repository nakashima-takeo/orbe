import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  func testReturningToTheListKeepsTheKeyOnTheFileThatWasEdited() throws {
    let paths = try changedFiles(2)
    let (tab, window) = tab(height: 900)
    let list = try openList(tab, paths)
    let diffs = try paths.map { try XCTUnwrap(list.diff(of: id($0, .workingTree))) }
    let documents = try diffs.map { try XCTUnwrap($0.document) }
    let lengths = { documents.map(\.text.length) }
    let type = {
      _ = (window.firstResponder as? NSView)?
        .perform(#selector(NSResponder.insertText(_:)), with: "1")
    }
    list.stack.keySurface = documents[1].surface
    XCTAssertTrue(window.makeFirstResponder(tab.group.view.editor.focusTarget))
    let start = lengths()
    type()
    XCTAssertEqual(lengths(), [start[0], start[1] + 1], "前提: 後ろのファイルで打っている")

    tab.group.editor.show(documents[1])
    tab.group.view.editor.layoutSubtreeIfNeeded()
    for document in documents { XCTAssertTrue(document.waitUntilCaughtUp()) }
    tab.group.editor.selectScreen(.changes)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    XCTAssertEqual(diffs.map(\.content), [.loading, .loading], "前提: 戻った直後は、どちらも揃っていない")

    XCTAssertTrue(documents[0].waitUntilCaughtUp())
    XCTAssertEqual(diffs.map(\.content), [.ready, .loading], "前提: 先頭のファイルだけが揃った")
    XCTAssertNil(list.stack.keySurface, "後ろのファイルの差分が揃うまで、行き先を決めない")
    type()
    XCTAssertEqual(lengths(), [start[0], start[1] + 1], "待っている間の字は、どのファイルにも入らない")

    XCTAssertTrue(documents[1].waitUntilCaughtUp())
    XCTAssertTrue(list.stack.keySurface === documents[1].surface, "編集していたファイルに戻る")
    type()
    XCTAssertEqual(lengths(), [start[0], start[1] + 2], "続きの字は、編集していたファイルに入る")
  }

  func testTheKeyWaitsWhileTheLastSectionIsMadeAgain() throws {
    let fixture = try waitingList()
    let list = fixture.list
    XCTAssertEqual(list.diff(of: fixture.first)?.content, .ready, "前提: 先頭の区画は揃っている")
    XCTAssertNil(list.stack.keySurface, "読み込み中の区画を待つ")

    fixture.source.answer(.shown)
    let diff = try XCTUnwrap(list.diff(of: fixture.last))
    XCTAssertEqual(diff.content, .ready, "前提: 作り直した差分が揃った")
    XCTAssertTrue(list.stack.keySurface === diff.newSurface, "行き先は、最後に行き先だった区画")
  }

  func testTheKeyMovesToTheFirstFileOnceTheAwaitedSectionCannotTakeIt() throws {
    let cases: [(String, (WaitingList) -> Void)] = [
      ("畳んだ", { $0.list.setCollapsed(true, of: $0.last) }),
      ("表示できない", { $0.source.answer(.unavailable(.failed)) }),
      ("一覧から無くなった", { $0.list.setFiles([$0.first]) }),
    ]
    for (label, act) in cases {
      let fixture = try waitingList()
      XCTAssertNil(fixture.list.stack.keySurface, "前提: 待っている（\(label)）")
      act(fixture)
      XCTAssertEqual(fixture.list.keySection, fixture.first, label)
      XCTAssertTrue(
        fixture.list.stack.keySurface === fixture.list.diff(of: fixture.first)?.newSurface, label)
    }
  }

  func testTheKeyMovesToTheFirstFileIfTheLastSectionCannotBeMade() throws {
    let fixture = try waitingList(remakes: false)
    XCTAssertTrue(fixture.list.failed.contains(fixture.last), "前提: 作れなかった")
    XCTAssertEqual(fixture.list.keySection, fixture.first)
    XCTAssertTrue(
      fixture.list.stack.keySurface === fixture.list.diff(of: fixture.first)?.newSurface)
  }

  private struct WaitingList {
    let list: EditorDiffList
    let first: EditorDiff.Key
    let last: EditorDiff.Key
    let source: AnsweredSource
  }

  private func waitingList(remakes: Bool = true) throws -> WaitingList {
    let surfaces = EditorSurfaces(queriesRoot: nil)
    let keys = ["a.swift", "b.swift"].map {
      EditorDiff.Key(root: "/work", path: $0, kind: .staged)
    }
    let sources = keys.map { _ in AnsweredSource() }
    var fails = false
    let list = try EditorDiffList(
      shape: .files, files: keys, surfaces: surfaces,
      documentStack: { _ in preconditionFailure("ステージ済みの差分は文書の面を借りない") },
      makeDiff: { key in
        if fails { throw EditorSurfaceError.noMetalDevice }
        return EditorDiff(
          id: key, source: sources[key == keys[0] ? 0 : 1], surfaces: surfaces)
      })
    addTeardownBlock { list.close() }
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    list.present(.inline, widths: DiffSideSplit.Widths(left: 400, right: 400))
    pumpMain(
      until: { keys.allSatisfy { list.diff(of: $0)?.content == .ready } }, "前提: どちらも揃う")
    list.stack.keySurface = list.diff(of: keys[1])?.newSurface
    XCTAssertEqual(list.keySection, keys[1], "前提: 後ろの区画がキーの行き先")

    sources[1].resolution = .wait
    fails = !remakes
    XCTAssertTrue(list.remake(keys[1]))
    XCTAssertNil(list.diff(of: keys[1]), "前提: まだ用意していない")
    XCTAssertNil(list.stack.keySurface, "用意していない区画を待つ")
    pumpMain(
      until: { list.diff(of: keys[1])?.content == .loading || list.failed.contains(keys[1]) },
      "作り直した差分が読み込み中になるか、作れないと決まる")
    return WaitingList(list: list, first: keys[0], last: keys[1], source: sources[1])
  }
}

@MainActor
private final class AnsweredSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  var resolution = EditorDiff.Resolution.shown

  func answer(_ next: EditorDiff.Resolution) {
    resolution = next
    onChange?(.material)
  }

  func resolve() -> EditorDiff.Resolution { resolution }
  var isCaughtUp: Bool { true }
}

extension EditorDiff.Resolution {
  fileprivate static var shown: Self {
    .revisionsReplacing(EditorDiff.SideTexts(old: "let a = 1\n", new: "let a = 2\nlet b = 3\n"))
  }
}
