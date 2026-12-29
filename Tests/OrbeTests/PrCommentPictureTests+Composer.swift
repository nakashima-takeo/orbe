import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PrCommentPictureTests {
  func testReplyButtonsStayInsideTheBoxAtNarrowWidths() throws {
    for pending in [nil, PullRequestState.KnownPendingReview(comments: 12)] {
      for language in [Language.ja, .en] {
        for width: CGFloat in [240, 420] {
          let thread = zone([comment("sent", pending: false)])
          thread.language = language
          thread.pendingReview = pending
          thread.composer.setText("返信", on: nil)
          let picture = thread.picture(width: width)
          let card = try XCTUnwrap(
            picture.layers.flatMap { $0.layer.elements }.lazy.compactMap { element -> CGRect? in
              guard case .box(let box) = element, box.shadow != nil else { return nil }
              return box.frame
            }.first)
          let replies = buttons(of: picture).filter {
            if case .reply = $0.key { true } else { false }
          }.map(\.value)
          let name = "\(pending == nil ? "すぐ公開" : "未送信のレビュー")・\(language)・幅 \(width)"
          XCTAssertEqual(replies.count, pending == nil ? 3 : 2, "前提: 返信のボタンが出ている（\(name)）")
          for (index, button) in replies.enumerated() {
            XCTAssertTrue(card.contains(button), "ボタンが箱からはみ出す（\(name)）")
            for other in replies[(index + 1)...] {
              XCTAssertFalse(button.intersects(other), "ボタンが重なる（\(name)）")
            }
          }
          for label in texts(of: picture) {
            let extent = CGRect(x: label.origin.x, y: label.origin.y, width: label.width, height: 0)
            for button in replies where !button.contains(extent) {
              XCTAssertFalse(
                button.minY <= extent.minY && extent.minY <= button.maxY
                  && extent.minX < button.maxX && button.minX < extent.maxX,
                "「\(label.string)」がボタンに掛かる（\(name)）")
            }
          }
        }
      }
    }
  }
}
