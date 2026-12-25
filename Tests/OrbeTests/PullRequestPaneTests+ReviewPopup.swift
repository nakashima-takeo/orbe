import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestPaneTests {
  func testCommandUpInTheListOpensTheReviewAndSendingReturnsToTheList() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let review = hosted.pane.reviewPopup
    pumpMain(
      until: { review.canOpen && hosted.pane.pullRequest.state?.diffEnds != nil },
      "前提: レビューを開けて、diff の両端が揃う")
    hosted.pane.pullRequest.select(.file("b.swift"))
    pumpMain(until: { hosted.window.firstResponder === hosted.list }, "前提: 一覧に焦点")

    let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key(up)))
    XCTAssertTrue(review.isOpen, "ポップアップが開く")
    pumpMain(
      until: {
        self.messageField(in: hosted.pane.dockHost).map { hosted.window.firstResponder === $0 }
          ?? false
      }, "全体へのコメント欄に焦点が入る")

    let field = try XCTUnwrap(messageField(in: hosted.pane.dockHost))
    field.insertText("見ました", replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(hosted.pane.performKeyEquivalent(with: .key("\r")))
    pumpMain(until: { !review.isOpen }, "送信が通って閉じる")
    pumpMain(until: { hosted.window.firstResponder === hosted.list }, "焦点は一覧へ戻る")
    XCTAssertEqual(hosted.pane.pullRequest.selection, .file("b.swift"), "選択は開く前のまま")
  }

  func testAReviewOpenedAfterAChangeWhileHiddenClosesOnlyWhenThePullRequestChangesAgain() throws {
    let root = try registeredRoot()
    let hosted = host(root)
    shownWithRows(hosted)
    let other = host(root)
    shownWithRows(other)
    let previous = try XCTUnwrap(hosted.pane.pullRequest.state)
    hosted.tab.group.view.show(.tab, animated: false)
    gitHub.number = 10
    other.pane.pullRequest.refresh()
    pumpMain(
      until: { other.pane.pullRequest.state.map { $0 !== previous && $0.review != nil } ?? false },
      "前提: ほかの面が次の PR を見る")
    hosted.tab.group.view.show(.editor, animated: false)
    let field = try openReview(hosted)
    let review = hosted.pane.reviewPopup
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    XCTAssertTrue(state !== previous, "前提: 次の PR で開く")
    field.setMarkedText(
      "かきかけ", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))

    hosted.pane.pullRequest.toggleViewed("b.swift")
    XCTAssertTrue(state.isViewed("b.swift"), "前提: 同じ PR の知らせ")
    XCTAssertTrue(review.isOpen, "同じ PR の知らせでは閉じない")
    XCTAssertTrue(field.hasMarkedText(), "変換中の字を確定しない")
    XCTAssertEqual(state.reviewDraft.body, "")

    gitHub.number = 11
    hosted.pane.pullRequest.refresh()
    pumpMain(
      until: { hosted.pane.pullRequest.state.map { $0 !== state } ?? false }, "前提: PR が替わる")
    XCTAssertFalse(review.isOpen, "PR が替わった知らせで閉じる")
  }

  func testTheReviewFieldLastsWhileAFailureCardComesAndGoes() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let field = try openReview(hosted)
    let review = hosted.pane.reviewPopup
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    let dock = hosted.pane.dockHost
    field.setMarkedText(
      "かきかけ", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    pumpMain(until: { dock.itemFrames.count == 1 }, "前提: 置き場にはポップアップだけ")

    for (fails, cards) in [(true, 1), (false, 0)] {
      gitHub.contentFails = fails
      state.reload()
      pumpMain(until: { (state.contentFailure != nil) == fails }, "前提: 中身の読みの答えが届く")
      pumpMain(until: { dock.itemFrames.count == 1 + cards }, "前提: 札が \(cards) 枚")
      nextTurn()
      XCTAssertTrue(review.isOpen, "札が \(cards) 枚: ポップアップは開いたまま")
      XCTAssertTrue(messageField(in: dock) === field, "札が \(cards) 枚: 欄は同じ欄のまま")
      XCTAssertTrue(hosted.window.firstResponder === field, "札が \(cards) 枚: 焦点は欄に残る")
      XCTAssertTrue(field.hasMarkedText(), "札が \(cards) 枚: 変換中の字が残る")
    }
  }

  func testAReopenedReviewStartsAFreshFieldFromTheDraftAndEscapeClosesIt() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let first = try openReview(hosted)
    let review = hosted.pane.reviewPopup
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    let escape = { (isRepeat: Bool) in
      self.deliverKeyDown(.key("\u{1b}", [], isRepeat: isRepeat), to: hosted.window)
    }
    first.insertText("前の", replacementRange: NSRange(location: NSNotFound, length: 0))
    first.setMarkedText(
      "かきかけ", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    escape(false)
    XCTAssertTrue(review.isOpen, "変換中の esc では閉じない")
    XCTAssertTrue(first.hasMarkedText(), "前提: 変換中のまま")
    review.toggle()
    XCTAssertFalse(review.isOpen, "前提: 「レビュー」のボタンを押したときと同じ口で閉じる")
    XCTAssertEqual(state.reviewDraft.body, "前のかきかけ", "変換中の字は確定して書きかけに入る")

    let second = try openReview(hosted)
    XCTAssertFalse(second === first, "開き直した欄は新しい欄")
    XCTAssertEqual(second.string, "前のかきかけ", "書きかけから始まる")
    XCTAssertFalse(second.hasMarkedText())

    escape(false)
    XCTAssertFalse(review.isOpen, "esc で閉じる")
    pumpMain(until: { hosted.window.firstResponder === hosted.list }, "焦点は一覧へ戻る")
    XCTAssertEqual(state.reviewDraft.body, "前のかきかけ", "esc で閉じても書きかけは残る")
    let repeated = NSEvent.key("\u{1b}", [], isRepeat: true)
    XCTAssertTrue(hosted.pane.keyRepeatIsSwallowed(repeated), "押し続けて届いた esc は捨てる")
    XCTAssertFalse(hosted.pane.keyRepeatIsSwallowed(.key("j", [])), "前提: 押し続けでない打鍵は届く")
    XCTAssertFalse(hosted.pane.keyRepeatIsSwallowed(repeated), "押し続けでない打鍵の後は捨てない")
  }

  func testAReviewClosesAndCannotBeSentOnceThePullRequestIsNoLongerOpen() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let field = try openReview(hosted)
    let review = hosted.pane.reviewPopup
    let state = try XCTUnwrap(hosted.pane.pullRequest.state)
    field.insertText("見ました", replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(review.canSubmit, "前提: 送れる")

    gitHub.state = .merged
    state.reload()
    pumpMain(until: { state.content?.state == .merged }, "前提: マージされたと読む")
    XCTAssertFalse(review.isOpen, "閉じる")
    review.requestOpen()
    XCTAssertFalse(review.isOpen, "開き直せない")
    XCTAssertFalse(state.canSubmitReview(composing: ""), "送れない")
    XCTAssertFalse(state.submitReview { _ in }, "送信を受け付けない")
    XCTAssertEqual(gitHub.reviewWrites, [])
  }
}
