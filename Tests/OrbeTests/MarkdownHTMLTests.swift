import XCTest

@testable import Orbe

/// 整形表示に渡す HTML への変換のうち、Orbe が cmark に足した前処理。
///
/// 壊れると何が起きるか。`---` で始まる文書の本文が黙って消える。脚注の説明が消える。終わっていない作業に完了の印が付く。
final class MarkdownHTMLTests: OrbeTestCase {
  /// 先頭の設定欄は、閉じていれば出さない。閉じていなければ設定欄ではなく、続く字をすべて残す。
  func testOnlyClosedFrontMatterIsHidden() {
    let closed = MarkdownHTML("---\r\ntitle: 設定\r\n---\r\n\r\n本文\r\n").html
    XCTAssertFalse(closed.contains("設定"), closed)
    XCTAssertTrue(closed.contains("本文"), closed)

    let unclosed = MarkdownHTML("---\n\n前の段落\n\n後の段落\n").html
    XCTAssertTrue(unclosed.contains("前の段落"), unclosed)
    XCTAssertTrue(unclosed.contains("後の段落"), unclosed)
  }

  /// 脚注の参照も定義の行も、書かれた字のまま残る。
  func testFootnotesStayAsWritten() {
    let html = MarkdownHTML("本文[^1]の続き\n\n[^1]: 脚注の説明\n").html
    XCTAssertTrue(html.contains("本文[^1]の続き"), html)
    XCTAssertTrue(html.contains("[^1]: 脚注の説明"), html)
  }

  /// タスクの完了は、行頭の印だけで決まる。
  func testATaskIsDoneOnlyByItsOwnMark() {
    let undone = MarkdownHTML("- [ ] `[x]` を付ける\n").html
    XCTAssertTrue(undone.contains("type=\"checkbox\""), undone)
    XCTAssertFalse(undone.contains("checked"), undone)
    let done = MarkdownHTML("- [x] 済んだ作業\n").html
    XCTAssertTrue(done.contains("checked"), done)
  }
}
