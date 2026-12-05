import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 面の並びの左右の面の区画の、折り返す 2 面（並列の差分）——上から同じ順番の項目の高さが、段の多い方に揃い、片方で
/// 打てば同じ確定でもう片方の高さも変わり、相手が閉じるか外れれば段の数に戻る。壊れると、並列の差分で左右の対応する行の上端が
/// ずれる・打つたびに片側だけが 1 コマ遅れて動く・インラインに替えた後も、行の下に字の無い段が残る・並列の差分から
/// 離れるときや版が変わるときに、手放す面が全部の行を折り返し直して待たされる。
@MainActor
final class SurfacePairTests: EngineTestCase {
  let size = CGSize(width: 400, height: 300)

  /// 折り返す並列の構成（型 0 は斜線の詰め物。面が作る空きにも当てる）。
  var side: SurfacePresentation {
    SurfacePresentation(
      showsMinimap: false, showsMarks: false,
      lineStyles: [
        LineStyle(background: .hatch(color: .white, width: 1, spacing: 6)),
        LineStyle(background: .color(NSColor(srgbRed: 0.5, green: 0, blue: 0, alpha: 1))),
      ], gapStyle: 0)
  }

  /// `lengths` の長さ（字の数）の行を並べた本文。
  func text(_ lengths: [Int]) -> String {
    lengths.map { length in
      String(repeating: "abcdefghi ", count: length / 10 + 1).prefix(max(1, length))
    }.joined(separator: "\n")
  }

  /// 左右の本文を開いて、折り返す並列の構成にし、並びの左右の面の区画に載せた 2 面（キーの行き先は右の面）。`style` は
  /// 2 面の見え方。
  func pair(
    _ left: String, _ right: String, style: TextSurfaceStyle? = nil
  ) throws -> (left: Opened, right: Opened) {
    let a = try open(left, size: size, style: style, placed: false)
    let b = try open(right, size: size, style: style, placed: false)
    for opened in [a, b] { opened.surface.setPresentation(side, rows: SurfaceRows()) }
    stacks.append(stackPair(a.surface, b.surface, size: size))
    return (a, b)
  }

  /// `pair` が載せた並び。
  var stacks: [MetalSurfaceStack] = []

  /// 面の項目（文書の行と差し込んだ行。上から）の段の数と高さ。
  func items(_ opened: Opened) -> [[Int]] {
    let rows = opened.surface.rows
    let lineCount = opened.document.text.lineCount
    var result: [[Int]] = []
    var block = 0
    for line in 0...lineCount {
      while block < rows.count, rows.boundaries[block] == line {
        if case .lines(let run) = rows.contents[block] {
          for offset in run.indices {
            result.append([
              rows.segments(ofInserted: offset, inBlock: block),
              rows.height(ofInserted: offset, inBlock: block),
            ])
          }
        }
        block += 1
      }
      if line < lineCount {
        result.append([rows.segments(ofLine: line), rows.height(ofLine: line)])
      }
    }
    return result
  }

  /// 2 面の対の項目の高さが段の多い方で、対の無い項目の高さが段の数であること。
  func assertPaired(
    _ pair: (left: Opened, right: Opened), _ message: String = "", file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let (left, right) = (items(pair.left), items(pair.right))
    let paired = min(left.count, right.count)
    for (own, other) in [(left, right), (right, left)] {
      let expected = own.enumerated().map { index, item in
        index < paired ? max(item[0], other[index][0]) : item[0]
      }
      XCTAssertEqual(own.map { $0[1] }, expected, message, file: file, line: line)
    }
  }

  /// 結ぶと、対の行の高さが段の多い方に揃い、上端が左右で同じになる。
  func testSharingAlignsThePairedLines() throws {
    let both = try pair(text([10, 150, 10, 10, 60]), text([120, 10, 10, 200, 10, 10, 90]))
    assertPaired(both)
    XCTAssertGreaterThan(items(both.left)[0][1], 1, "前提: 短い行が、相手の折り返した行の高さになる")
    for line in 0...5 {
      XCTAssertEqual(
        both.left.surface.rows.unit(ofLine: line), both.right.surface.rows.unit(ofLine: line),
        "行 \(line) の上端")
    }
    XCTAssertEqual(
      items(both.right)[6], [items(both.right)[6][0], items(both.right)[6][0]], "対の無い行は段の数")
  }

  /// 右の面で打って行の段の数が変わると、同じ確定で、左の面の対の行の高さも変わる（出す前に揃っている）。
  func testTypingOnOneSideResizesThePartnersLine() throws {
    let both = try pair(text([10, 10, 10]), text([10, 10, 10]))
    let (left, right) = (both.left.surface, both.right.surface)
    left.flush()
    XCTAssertEqual(items(both.left).map { $0[1] }, [1, 1, 1])
    right.selectedRange = NSRange(location: both.right.document.text.lineStart(1), length: 0)
    right.placed.view.insertText(String(repeating: "word ", count: 30))
    XCTAssertGreaterThan(items(both.right)[1][0], 1, "前提: 打った行が折り返す")
    assertPaired(both)
    XCTAssertEqual(left.rows.unit(ofLine: 2), right.rows.unit(ofLine: 2))
    XCTAssertGreaterThan(left.material.read().rows.height(ofLine: 1), 1, "左の面の並びも、同じ出す 1 回で出る")
    right.selectedRange = NSRange(location: both.right.document.text.lineStart(1), length: 150)
    right.placed.view.insertText("x")
    assertPaired(both)
    XCTAssertEqual(items(both.left).map { $0[1] }, [1, 1, 1], "段が減れば、相手の行の高さも戻る")
  }

  /// 行を足して項目の数が食い違う間は、短い方の数までが対。並びを置き直して項目の数が揃えば、また全部が対になる。
  func testAddingLinesRepairsOnceTheRowsArePlaced() throws {
    let both = try pair(text([150, 10, 150, 10]), text([10, 150, 10, 150]))
    let (left, right) = (both.left.surface, both.right.surface)
    right.selectedRange = NSRange(location: both.right.document.text.lineStart(1), length: 0)
    right.placed.view.insertText("new\n")
    XCTAssertEqual(items(both.right).count, 5)
    assertPaired(both, "項目の数が食い違う間")
    left.setRows(
      SurfaceRows(insertions: [RowInsertion(line: 1, content: .lines([InsertedLine(style: 0)]))]))
    assertPaired(both, "詰め物を置いた後")
    XCTAssertEqual(items(both.left)[1], [1, 1], "足した行の相手の詰め物")
    XCTAssertEqual(left.rows.unit(ofLine: 4), right.rows.unit(ofLine: 5))
  }

  /// 複数のカーソルで、行が減る編集と増える編集を一度に打ち、全体の行の数が変わらなくても、2 か所の間の対は揃う。
  func testEditsThatRemoveAndAddLinesAtOnceKeepThePairsBetweenAligned() throws {
    // 離れた 2 か所だけを揃え、間の対を辿らない長さの本文。
    let lengths = (0..<40).flatMap { _ in [10, 150, 10, 90, 10, 150, 40, 10, 200, 10] }
    let both = try pair(text(lengths.reversed()), text(lengths))
    let right = both.right.surface
    let text = both.right.document.text
    let joining = NSRange(
      location: text.lineStart(1) + 5, length: text.lineStart(3) + 2 - (text.lineStart(1) + 5))
    right.inputScope {
      right.editor.select(
        CursorList(.selecting(joining), others: [Cursor(text.lineStart(7) + 3)]), reveal: .none)
    }
    right.placed.view.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertEqual(both.right.document.text.lineCount, text.lineCount, "前提: 行の数は打ち消し合って同じ")
    assertPaired(both)
  }

  /// 幅を変えると、2 面とも折り返し直して揃え直す。
  func testResizingBothSurfacesRealigns() throws {
    let both = try pair(text([10, 150, 10, 60]), text([120, 10, 10, 200]))
    transactMetalTextSurfaces {
      for opened in [both.left, both.right] {
        opened.surface.viewStateDidChange(
          size: CGSize(width: 260, height: 300), scale: 2, visible: false)
      }
    }
    assertPaired(both)
    XCTAssertGreaterThan(items(both.left)[1][0], 3, "前提: 狭くなって段が増えた")
  }

  /// 折り返すかは 2 面の字の量の和で決まり、片方で打って和が上限をまたぐと、打っていない面も同じ確定で切り替わる。
  /// 和だけが上限を超えている 2 面は、片方を閉じると、残った面が自分の字の量で折り返す。閉じた面は、まとめた操作の中で
  /// 確定を待っていた取引も、閉じた後に開いた取引も確定しない（折り返し直さない）。
  func testThePairSwitchesWrappingTogetherWhenTheSumCrossesTheLimit() throws {
    let texts = (text([150, 10, 10]), text([10, 150, 10]))
    let style = Self.style(wrapLimit: texts.0.utf8.count + texts.1.utf8.count + 3)
    let both = try pair(texts.0, texts.1, style: style)
    let (left, right) = (both.left.surface, both.right.surface)
    XCTAssertNotNil(left.rows.wrapping, "前提: 和が上限以下なら折り返す")
    assertPaired(both)
    right.selectedRange = NSRange(location: both.right.document.text.lineStart(2), length: 0)
    right.placed.view.insertText("over")
    XCTAssertNil(right.rows.wrapping, "和が上限を超えた")
    XCTAssertNil(left.rows.wrapping, "打っていない面も、同じ確定で折り返しを外す")
    right.placed.view.deleteBackward(nil)
    XCTAssertNotNil(right.rows.wrapping)
    XCTAssertNotNil(left.rows.wrapping, "和が上限以下に戻れば、2 面とも折り返す")
    assertPaired(both)
    right.placed.view.insertText("r")
    XCTAssertNil(left.rows.wrapping, "前提: 和が上限を超えた")
    transactMetalTextSurfaces {
      right.viewStateDidChange(size: size, scale: 2, visible: false)
      right.close()
    }
    XCTAssertNotNil(left.rows.wrapping, "残った面の字の量は上限以下")
    XCTAssertNil(right.rows.wrapping, "閉じた面は、確定を待っていた取引を確定しない")
    right.viewStateDidChange(size: size, scale: 2, visible: false)
    XCTAssertNil(right.rows.wrapping, "閉じた後に開いた取引も確定しない")
  }

  /// 相手の面を閉じるか、並びが相手の関係を解くと、残った面の項目の高さは段の数に戻る。
  func testLosingThePartnerRestoresTheHeights() throws {
    let both = try pair(text([10, 150, 10]), text([120, 10, 10]))
    let right = both.right
    XCTAssertNotEqual(items(right).map { $0[0] }, items(right).map { $0[1] }, "前提: 揃えた高さが在る")
    both.left.surface.close()
    XCTAssertEqual(items(right).map { $0[0] }, items(right).map { $0[1] })
    let next = try open(text([10, 150, 10]), size: size, placed: false)
    next.surface.setPresentation(side, rows: SurfaceRows())
    let stack = try XCTUnwrap(stacks.first)
    stack.setSections(
      [StackSection(id: "pair", body: .pair(left: next.surface, right: right.surface))],
      layout: StackLayout(leftWidth: size.width))
    XCTAssertNotEqual(items(right).map { $0[0] }, items(right).map { $0[1] }, "前提: 結び直せば揃う")
    stack.setSections(
      [StackSection(id: "right", body: .surface(right.surface))], layout: StackLayout())
    XCTAssertNil(right.surface.partner, "前提: 左右の面の区画でなくなれば外れる")
    XCTAssertEqual(items(right).map { $0[0] }, items(right).map { $0[1] })
  }

  /// 相手が閉じて確定を待つ取引を持った面は、まとめた操作の中で並びから外して手放せば、操作の終わりを待たずに手放され、
  /// 確定しない（手放す面で、全部の行を折り返し直さない）。手放した面の取引は、確定の後の仕事を止めない。
  func testReleasingASurfaceDropsItsHeldTransaction() throws {
    let left = try open(text([10, 150, 10]), size: size, placed: false)
    left.surface.setPresentation(side, rows: SurfaceRows())
    var right: MetalTextSurface? = MetalTextSurface(
      style: Self.style(), omittedLabel: { "+\($0)" })
    right?.viewStateDidChange(size: size, scale: 2, visible: false)
    right?.setPresentation(side, rows: SurfaceRows())
    let stack = stackPair(left.surface, try XCTUnwrap(right), size: size)
    weak var released = right
    var settled = false
    transactMetalTextSurfaces {
      left.surface.close()
      XCTAssertEqual(released?.transaction?.held, true, "前提: 残る面は、確定を待つ取引を持つ")
      stack.setSections([], layout: StackLayout())
      right = nil
      XCTAssertNil(released, "確定を待つ取引を持っていても、手放した面は、操作の終わりを待たずに無くなる")
    } then: {
      settled = true
    }
    XCTAssertTrue(settled, "手放した面の取引は、確定の後の仕事を止めない")
  }
}
