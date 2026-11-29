import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// スレッドの絵の、狭い幅での並び。壊れると、札・カード・コメントの行の左の並び（書いた人・「未送信」・行・本文）が
/// 「編集」「削除」に重なって読めなくなり、重なった所を押すと「削除」が当たって、未送信のコメントが確認なしに消える。
@MainActor
final class PrCommentPictureTests: OrbeTestCase {
  private func comment(_ id: String, pending: Bool) -> GitHubPullRequestReview.Comment {
    .init(
      id: id, author: "a-rather-long-login-name", body: "本文の先頭の 1 行。本文の先頭の 1 行。",
      createdAt: Date(timeIntervalSince1970: 100), isPending: pending, canEdit: true,
      canDelete: true)
  }

  private func zone(_ comments: [GitHubPullRequestReview.Comment]) -> PrCommentZone {
    let lines = GitHubLineRange(
      start: GitHubLine(side: .new, line: 146), end: GitHubLine(side: .new, line: 147))
    return PrCommentZone(
      subject: .thread(
        GitHubPullRequestReview.Thread(
          id: "T", path: "a.txt", lines: lines, isResolved: false, canReply: true,
          canResolve: true, canUnresolve: false, comments: comments)), lines: lines,
      fieldID: "thread:T")
  }

  /// 絵 `picture` の「編集」「削除」の矩形に、ほかの字が掛からず、ほかの押せる場所も重ならない。
  private func assertEditAndDeleteAreClear(
    _ picture: ZonePicture, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    var buttons: [(control: PrCommentControl, frame: CGRect)] = []
    /// 字の行の文と、矩形（字の幅と基線の点だけを持つ、高さ 0）。
    var texts: [(string: String, extent: CGRect)] = []
    for (origin, layer) in picture.layers {
      for element in layer.elements {
        switch element {
        case .button(let button):
          guard let control = button.id.base as? PrCommentControl else { continue }
          buttons.append((control, button.frame.offsetBy(dx: origin.x, dy: origin.y)))
        case .text(let text):
          texts.append(
            (
              text.runs.map(\.string).joined(),
              CGRect(
                x: origin.x + text.origin.x, y: origin.y + text.origin.y,
                width: ZoneTextLayout.width(text.runs), height: 0)
            ))
        default: continue
        }
      }
    }
    let guarded = buttons.filter {
      switch $0.control {
      case .edit, .delete: true
      default: false
      }
    }
    XCTAssertFalse(guarded.isEmpty, "前提: 「編集」か「削除」が出ている（\(message)）", file: file, line: line)
    let labels = Set(
      [L10nKey.editorPrCommentEdit, .editorPrCommentDelete].map { L10n.string($0, .ja) })
    for button in guarded {
      for other in buttons where other.control != button.control {
        XCTAssertFalse(
          other.frame.intersects(button.frame),
          "\(other.control) が \(button.control) に重なる（\(message)）", file: file, line: line)
      }
      for text in texts where !labels.contains(text.string) {
        let overlaps =
          button.frame.minY <= text.extent.minY && text.extent.minY <= button.frame.maxY
          && text.extent.minX < button.frame.maxX && button.frame.minX < text.extent.maxX
        XCTAssertFalse(
          overlaps, "「\(text.string)」が \(button.control) に掛かる（\(message)）", file: file,
          line: line)
      }
    }
  }

  /// 狭い幅でも、札・カード・開いたスレッドのコメントの行の「編集」「削除」に、左の並びの字と、スレッドを開く押せる場所が
  /// 重ならない。
  func testEditAndDeleteStayClearOfTheLeftSideAtNarrowWidths() {
    for width: CGFloat in [200, 254, 280, 320, 400, 900] {
      let banner = zone([comment("own", pending: true)])
      banner.language = .ja
      banner.isCollapsed = true
      assertEditAndDeleteAreClear(banner.picture(width: width), "札・幅 \(width)")

      let own = comment("own", pending: true)
      banner.setEdits(["own": PullRequestState.EditDraft(body: own.body, comment: own)])
      assertEditAndDeleteAreClear(banner.picture(width: width), "カード・幅 \(width)")

      let thread = zone([comment("own", pending: true), comment("sent", pending: false)])
      thread.language = .ja
      assertEditAndDeleteAreClear(thread.picture(width: width), "コメントの行・幅 \(width)")
    }
  }
}
