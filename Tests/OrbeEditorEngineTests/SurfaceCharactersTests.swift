import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面が自分の編集でずらした字の範囲が、文書が同じ編集でずらした対から作る範囲と一致すること。編集は本物の入力の経路
/// （IME の呼び出し・コマンド・undo・丸ごとの差し替え）で送る。壊れると、日本語の変換の途中で変わった字の地が未確定の全体へ
/// 広がり、裏の結果が届くと戻る（ちらつく）。
@MainActor
final class SurfaceCharactersTests: EngineTestCase {
  /// 変換の更新は未確定の全体を置き換えるが、範囲が広がるのは字の変わった所だけ。
  func testACompositionUpdateWidensOnlyTheChangedCharacters() throws {
    let opened = try openDiff("挨拶\n", base: "挨拶かな\n")
    opened.surface.selectedRange = NSRange(location: 2, length: 0)
    replay([.mark("かなた")], on: opened)
    settle(opened)
    let columns = { opened.surface.characters.spans(ofLine: 0).map(\.columns) }
    XCTAssertEqual(columns(), [4..<5], "前提: 足した「た」だけ")
    replay([.mark("かなたち")], on: opened)
    XCTAssertEqual(columns(), [4..<6])
    assertRangesMatch(opened, "更新の後")
  }

  /// 複数カーソルの変換の更新・確定・取り消しと、打鍵・改行・削除・丸ごとの差し替え・undo・redo。
  func testEditsMoveTheRangesLikeTheDocumentsPairs() throws {
    let opened = try openDiff(
      "挨拶 = 1\n挨拶 = 2\nlet a = 4\n", base: "挨拶かな = 1\n挨拶かな = 2\nlet a = 3\n")
    let (surface, view) = (opened.surface, opened.surface.placed.view)
    surface.inputScope {
      surface.editor.select(CursorList(Cursor(2), others: [Cursor(9)]), reveal: .none)
    }
    let undo = try XCTUnwrap(view.undoManager)
    let steps: [(String, () -> Void)] = [
      ("変換の始まり", { self.replay([.mark("かなた")], on: opened) }),
      ("変換の更新", { self.replay([.mark("かなたち"), .mark("かな達")], on: opened) }),
      ("変換の確定", { self.replay([.insert("かなた達")], on: opened) }),
      ("変換の取り消し", { self.replay([.mark("と"), .mark("とも"), .mark("")], on: opened) }),
      (
        "⌘Z での変換の取り消し",
        {
          self.replay([.mark("と"), .mark("とも")], on: opened)
          view.undo(nil)
        }
      ),
      ("打鍵", { surface.editor.perform(.insert("x")) }),
      ("改行", { surface.editor.perform(.newline(indents: true)) }),
      ("削除", { (0..<3).forEach { _ in surface.editor.perform(.deleteBackward) } }),
      ("丸ごとの差し替え", { surface.replaceAll(with: "挨拶かなた = 1\n間\n挨拶 = 2\nlet a = 45\n") }),
      ("undo", { while undo.canUndo { undo.undo() } }),
      ("redo", { while undo.canRedo { undo.redo() } }),
    ]
    for (name, edit) in steps {
      settle(opened)
      XCTAssertFalse(surface.characters.document.isEmpty, "前提: 範囲がある: \(name)")
      let before = text(opened.document)
      edit()
      assertRangesMatch(opened, name)
      if !name.contains("取り消し") {
        XCTAssertNotEqual(text(opened.document), before, "前提: 本文が変わる: \(name)")
      }
    }
  }

  /// `base` と比べる文書を開き、字の範囲の見え方を持つ構成で面を置く。
  private func openDiff(_ text: String, base: String) throws -> Opened {
    let opened = try open(text, name: "a.txt")
    _ = host(opened)
    fakeInputMethod(opened)
    opened.surface.setPresentation(
      SurfacePresentation(characterStyles: [CharacterStyle(background: .green)]),
      rows: SurfaceRows())
    opened.document.comparisonPurpose = .diff
    opened.document.baseline = base
    return opened
  }

  /// 裏の結果を待ち、載せる側と同じように、対から作った範囲を面に置く。
  private func settle(_ opened: Opened) {
    XCTAssertTrue(opened.document.waitUntilCaughtUp(timeout: 30))
    opened.surface.setCharacters(ranges(of: opened.document))
  }

  private func assertRangesMatch(
    _ opened: Opened, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(
      opened.surface.characters, ranges(of: opened.document), message, file: file, line: line)
  }

  private func ranges(of document: EditorDocument) -> SurfaceCharacters {
    var characters = SurfaceCharacters()
    characters.document.append(document.comparison.pairs, .new, style: 0)
    return characters
  }
}
