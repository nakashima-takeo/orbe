import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class PrCommentBodiesTests: OrbeTestCase {
  private let comment = (id: "C", body: "折り返す長さの本文。折り返す長さの本文。折り返す長さの本文。")
  private let unnumbered = PrCommentBody.Suggestion(line: nil, language: .ja)
  private let suggested = (id: "S", body: "```suggestion\nlet b = 2\nlet c = 3\n```")
  private let head = L10n.string(.editorPrSuggestion, .ja)

  private func labels(_ body: PrCommentBody) -> [String] {
    body.layer.elements.compactMap { element -> String? in
      guard case .text(let line) = element else { return nil }
      return line.runs.map(\.string).joined()
    }
  }

  private func typeset(_ bodies: PrCommentBodies, width: CGFloat) {
    _ = bodies.bodies([comment], suggestion: unnumbered, width: width)
    pumpMain(until: { !bodies.isTypesetting }, "幅 \(width) で組み終える")
  }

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

  func testSuggestionBlockRendersAsPlainCodeWhenSuggestionMaterialIsNil() {
    let body = PrCommentBody.make(
      suggested.body, comment: "description", suggestion: nil, width: 400)
    XCTAssertTrue(labels(body).isEmpty, "「提案」の見出しや + 行番号を出さない")
    XCTAssertEqual(body.layer.texts.map(\.typeset.content.string), ["let b = 2\nlet c = 3"])
  }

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
