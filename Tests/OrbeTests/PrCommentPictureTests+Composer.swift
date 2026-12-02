import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// スレッドの返信欄の、狭い幅での操作の段（入力欄の下の、案内とボタンの行）。壊れると、返信のボタンがスレッドの箱の外へはみ出して
/// 押せない。ボタンどうしや案内の字に重なり、重なった所を押すと、思ったのと違うボタンの返信（すぐ公開か、未送信のレビューに積むか）
/// が送られる。
extension PrCommentPictureTests {
  /// 返信欄の操作の段のボタンは、箱の最小の幅（240）でも、左右に並ぶ差分の片側の幅（420）でも、英語の文言でも、どちらの届け先
  /// （すぐ公開・未送信のレビューへ積む）でも、箱の中に収まり、互いに重ならず、ボタンに案内の字も掛からない。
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
