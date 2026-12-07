import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 本文の幅ごとに組んだコメントの本文の覚えと、提案の段の組み方。壊れると、幅を行き来するたびに本文を組み直して絵が
/// ちらつく・覚えの無い幅に移った間の本文が消える・書き換わったコメントの古い本文が出る。提案の行番号が提案の最初の行から
/// ずれる・提案の最初の行の番号が無いのに行番号が出る・行を消す提案が、直す提案と見分けられない・スレッドの付く行が
/// 動いても、提案が古い行番号のまま出る。
@MainActor
final class PrCommentBodiesTests: OrbeTestCase {
  private let comment = (id: "C", body: "折り返す長さの本文。折り返す長さの本文。折り返す長さの本文。")
  /// 提案の段の材料（行番号なし）。
  private let unnumbered = PrCommentBody.Suggestion(line: nil, language: .ja)
  /// 2 行に直す提案を持つコメント。
  private let suggested = (id: "S", body: "```suggestion\nlet b = 2\nlet c = 3\n```")
  private let head = L10n.string(.editorPrSuggestion, .ja)

  /// 組んだ本文 `body` の、選べない字（提案の頭・行番号・＋）の並び。
  private func labels(_ body: PrCommentBody) -> [String] {
    body.layer.elements.compactMap { element -> String? in
      guard case .text(let line) = element else { return nil }
      return line.runs.map(\.string).joined()
    }
  }

  /// 幅 `width` で問い、組み終えるまで待つ。
  private func typeset(_ bodies: PrCommentBodies, width: CGFloat) {
    _ = bodies.bodies([comment], suggestion: unnumbered, width: width)
    pumpMain(until: { !bodies.isTypesetting }, "幅 \(width) で組み終える")
  }

  /// 最近使った幅の覚えは、新しい幅を組んでも残り、問い直しても組み直さない。覚える幅には上限があり、使ってから最も時の
  /// 経った幅から捨てる（ライブリサイズで幅ごとの本文が溜まらない）。
  func testARecentlyUsedWidthStaysAfterNewWidths() {
    let bodies = PrCommentBodies()
    for width: CGFloat in [100, 200, 300] { typeset(bodies, width: width) }
    _ = bodies.bodies([comment], suggestion: unnumbered, width: 100)
    XCTAssertFalse(bodies.isTypesetting, "覚えた幅は組み直さない")
    typeset(bodies, width: 400)

    _ = bodies.bodies([comment], suggestion: unnumbered, width: 100)
    XCTAssertFalse(bodies.isTypesetting, "使い直した幅は、新しい幅を組んでも捨てない")
    _ = bodies.bodies([comment], suggestion: unnumbered, width: 200)
    XCTAssertTrue(bodies.isTypesetting, "使ってから最も時の経った幅は捨てる")
  }

  /// 覚えの無い幅では、裏で組む間、同じ本文をほかの幅で組んだものを返す。書き換わったコメントには、古い本文を返さない。
  func testAnUnknownWidthLendsAnotherWidthButNeverAStaleBody() throws {
    let bodies = PrCommentBodies()
    typeset(bodies, width: 100)

    let lent = try XCTUnwrap(
      bodies.bodies([comment], suggestion: unnumbered, width: 300)[comment.id])
    XCTAssertTrue(bodies.isTypesetting)
    XCTAssertEqual(lent.source, comment.body)
    pumpMain(until: { !bodies.isTypesetting }, "幅 300 で組み終える")

    let edited = (id: comment.id, body: "書き換えた本文")
    XCTAssertNil(bodies.bodies([edited], suggestion: unnumbered, width: 300)[comment.id])
    pumpMain(until: { !bodies.isTypesetting }, "書き換えた本文を組み終える")
    XCTAssertEqual(
      bodies.bodies([edited], suggestion: unnumbered, width: 300)[comment.id]?.source,
      edited.body)
  }

  /// 提案の段は、頭の「提案」と、直した後の行ごとの行番号（提案の最初の行から）と ＋ を持つ。行番号の材料が無ければ、行番号を
  /// 出さない。行を消す提案は、消す提案と分かる頭だけを持つ。
  func testASuggestionBlockNumbersItsLinesFromTheFirstLine() throws {
    let numbered = PrCommentBody.make(
      suggested.body, comment: "S", suggestion: .init(line: 54, language: .ja), width: 400)
    XCTAssertEqual(labels(numbered), [head, "54", "+", "55", "+"])
    XCTAssertEqual(numbered.layer.texts.map(\.typeset.content.string), ["let b = 2\nlet c = 3"])
    let plain = PrCommentBody.make(suggested.body, comment: "S", suggestion: unnumbered, width: 400)
    XCTAssertEqual(labels(plain), [head, "+", "+"])
    let deletion = PrCommentBody.make(
      "```suggestion\n```", comment: "S", suggestion: .init(line: 54, language: .ja), width: 400)
    XCTAssertEqual(labels(deletion), [L10n.string(.editorPrSuggestionDelete, .ja)])
  }

  /// 提案の段の材料が nil（PR の説明）のときは、suggestion コードブロックを提案 UI ではなく通常のコードブロックとして組む。
  func testSuggestionBlockRendersAsPlainCodeWhenSuggestionMaterialIsNil() {
    let body = PrCommentBody.make(
      suggested.body, comment: "description", suggestion: nil, width: 400)
    XCTAssertTrue(labels(body).isEmpty, "「提案」の見出しや + 行番号を出さない")
    XCTAssertEqual(body.layer.texts.map(\.typeset.content.string), ["let b = 2\nlet c = 3"])
  }

  /// 提案の最初の行の番号が変わったら（スレッドの付く行が動いた）、提案を持つ本文は、古い行番号で組んだものを返さずに
  /// 組み直す。提案の無い本文は、組み直さずに返す。
  func testAMovedSuggestionLineRetypesetsOnlyBodiesWithASuggestion() throws {
    let bodies = PrCommentBodies()
    let at = { (line: Int) in PrCommentBody.Suggestion(line: line, language: .ja) }
    _ = bodies.bodies([comment, suggested], suggestion: at(54), width: 400)
    pumpMain(until: { !bodies.isTypesetting }, "提案の最初の行を 54 として組み終える")

    XCTAssertNotNil(bodies.bodies([comment], suggestion: at(60), width: 400)[comment.id])
    XCTAssertFalse(bodies.isTypesetting, "提案の無い本文は組み直さない")
    XCTAssertNil(
      bodies.bodies([suggested], suggestion: at(60), width: 400)[suggested.id],
      "古い行番号で組んだ本文は返さない")
    XCTAssertTrue(bodies.isTypesetting, "提案を持つ本文は組み直す")
    pumpMain(until: { !bodies.isTypesetting }, "提案の最初の行を 60 として組み終える")
    let moved = try XCTUnwrap(
      bodies.bodies([suggested], suggestion: at(60), width: 400)[suggested.id])
    XCTAssertEqual(labels(moved), [head, "60", "+", "61", "+"])
  }

  /// スレッドの絵を描き直しても（ホバー）、組み終えた本文の層は同じ参照のまま置く（面が層を写し直さず、長い本文でも描き直しが
  /// 本文の長さに比例しない）。
  func testARedrawnThreadKeepsTheSameBodyLayer() throws {
    let zone = PrCommentZone(
      subject: .thread(
        GitHubPullRequestReview.Thread(
          id: "T", path: "a.txt", lines: .at(.new, 1), isResolved: false, canReply: true,
          canResolve: true, canUnresolve: false,
          comments: [
            .init(
              id: comment.id, author: "you", body: comment.body, createdAt: Date(), isPending: false
            )
          ])), lines: .at(.new, 1), fieldID: "thread:T")
    _ = zone.picture(width: 600)
    pumpMain(until: { !zone.isTypesetting }, "本文を組み終える")
    let bodyLayers = { (picture: ZonePicture) in
      picture.layers.map(\.layer).filter { !$0.texts.isEmpty }
    }
    let before = bodyLayers(zone.picture(width: 600))
    XCTAssertEqual(before.count, 1, "前提: 本文の層がある")

    zone.zone(.entered(PrCommentControl.resolve))
    let after = bodyLayers(zone.picture(width: 600))
    XCTAssertEqual(after.count, 1)
    XCTAssertTrue(after.first === before.first)
  }
}
