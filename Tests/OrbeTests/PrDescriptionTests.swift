import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR の概要の説明を裏で段の列にすること。壊れると、書き換わった説明を変換している間に説明が消えてスクロールの位置が先頭側へ
/// 戻る・説明を閉じて取り消した変換の段の列が後から入る・HTML のコメントだけの説明で「説明を表示」が出続け、押しても何も
/// 出ない。
@MainActor
final class PrDescriptionTests: OrbeTestCase {
  private let first = "最初の説明"
  private let edited = "書き換えた説明"

  /// 段の列の字。
  private func texts(_ description: PrDescription) -> [String]? {
    description.blocks?.map(\.text.string)
  }

  /// 本文 `source` を変換し終えるまで待つ。
  private func convert(_ description: PrDescription, _ source: String) {
    Task { await description.convert(source) }
    pumpMain(until: { description.isConverted(source) }, "\(source) を変換し終える")
  }

  /// 説明が書き換わっても、新しい本文を変換し終えるまでは前の本文の段の列を出し、変換し終えたら新しい段の列にする。
  func testAnEditedBodyKeepsThePreviousBlocksUntilConverted() {
    let description = PrDescription()
    convert(description, first)
    XCTAssertEqual(texts(description), [first])
    XCTAssertFalse(description.isConverted(edited))

    var shown: [[String]?] = []
    Task { await description.convert(edited) }
    pumpMain(
      until: {
        shown.append(texts(description))
        return description.isConverted(edited)
      }, "書き換えた説明を変換し終える")
    XCTAssertFalse(shown.contains { $0 == nil }, "変換している間も段の列を出す")
    XCTAssertEqual(shown.first, [first])
    XCTAssertEqual(texts(description), [edited])
  }

  /// 取り消した変換の段の列は残さない（取り消さなければ残る）。
  func testACancelledConversionLeavesNoBlocks() {
    for cancels in [true, false] {
      let description = PrDescription()
      var finished = false
      let task = Task {
        await description.convert(first)
        finished = true
      }
      if cancels { task.cancel() }
      pumpMain(until: { finished }, "変換が戻る")
      XCTAssertEqual(description.isConverted(first), !cancels, "取り消した: \(cancels)")
      XCTAssertEqual(texts(description), cancels ? nil : [first], "取り消した: \(cancels)")
    }
  }

  /// 字の無い説明は空。HTML のコメントと空白だけの説明は、変換し終えたところで空になる。字のある説明は空でない。
  func testABodyOfOnlyHTMLCommentsIsEmptyOnceConverted() {
    let description = PrDescription()
    XCTAssertTrue(description.isEmpty(""))

    let template = "<!-- 変更の概要を書く -->\n\n<!-- 確かめたことを書く -->\n"
    XCTAssertFalse(description.isEmpty(template), "変換し終えるまでは空と分からない")
    convert(description, template)
    XCTAssertTrue(description.isEmpty(template))

    convert(description, first)
    XCTAssertFalse(description.isEmpty(first))
  }
}
