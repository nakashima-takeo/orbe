import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR の diff の、自分のコメントの編集と削除。PR の中身とレビューのやりとりは差し替えの構造体が答える。
///
/// 壊れると何が起きるか: 人のコメントに「編集」「削除」が出る。「編集」を押しても欄が出ない・焦点が入らない。直していない本文を
/// 保存できる。保存が通っても欄が残る・通らなかったのに書きかけが消える。送信済みのコメントが確認なしに消える。
extension EditorDiffTests {
  /// スレッド T（新しい側の行 3）——自分のコメント `own`（編集と削除ができる）と、人の返信。
  func editableThread(pending: Bool, body: String = "元の本文") -> GitHubPullRequestReview.Thread {
    GitHubPullRequestReview.Thread(
      id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [
        .init(
          id: "own", author: "you", body: body, createdAt: Date(timeIntervalSince1970: 100),
          isPending: pending, canEdit: true, canDelete: true),
        .init(
          id: "theirs", author: "octocat", body: "返信", createdAt: Date(timeIntervalSince1970: 200),
          isPending: false),
      ])
  }

  /// 絵の差し込み `zone` の今の絵の、押せる場所。
  func controls(of zone: PrCommentZone) -> [PrCommentControl] {
    zone.picture(width: 600).layers.flatMap { $0.layer.elements }.compactMap { element in
      guard case .button(let button) = element else { return nil }
      return button.id.base as? PrCommentControl
    }
  }

  /// 「編集」「削除」は自分のコメントにだけ出る。「編集」を押すと、編集の欄が出て、改行を LF に揃えた本文が入り、焦点も入る。その
  /// コメントの行は「削除」だけになる。直していない間は保存できず、直して ⌘↵ で本文の更新を書き、通れば欄が消える。
  func testEditingAnOwnCommentSavesTheChangedBody() throws {
    let remote = Remote()
    remote.threads = [editableThread(pending: true, body: "1 行目\r\n2 行目")]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    XCTAssertTrue(controls(of: zone).contains(.edit(comment: "own")))
    XCTAssertTrue(controls(of: zone).contains(.delete(comment: "own")))
    XCTAssertFalse(controls(of: zone).contains(.edit(comment: "theirs")), "人のコメントには出ない")
    XCTAssertFalse(controls(of: zone).contains(.delete(comment: "theirs")))

    zone.zone(.pressed(PrCommentControl.edit(comment: "own")))
    let editor = try XCTUnwrap(zone.editors["own"]?.composer)
    XCTAssertEqual(editor.text, "1 行目\n2 行目")
    XCTAssertEqual(surface.primary, .field(editor.field.id), "編集の欄に焦点が入る")
    XCTAssertFalse(controls(of: zone).contains(.edit(comment: "own")), "編集している間は「削除」だけ")
    XCTAssertTrue(controls(of: zone).contains(.delete(comment: "own")))
    XCTAssertFalse(controls(of: zone).contains(.save(comment: "own")), "直していない間は保存できない")
    zone.zone(.pressed(PrCommentControl.save(comment: "own")))
    XCTAssertEqual(remote.writes, [])

    surface.replaceText(of: editor.field, with: "直した本文")
    XCTAssertTrue(controls(of: zone).contains(.save(comment: "own")))
    remote.holds = true
    editor.field.didSubmit?(editor.field)
    XCTAssertEqual(remote.writes, [.updateComment("own", body: "直した本文")])
    pumpMain(until: { zone.isWriting }, "書き込みの最中の姿になる")
    remote.threads = [editableThread(pending: true, body: "直した本文")]
    remote.holds = false
    remote.held.removeFirst()()
    pumpMain(until: { zone.editors.isEmpty && !zone.isWriting }, "保存が通り、編集の欄が消える")
    XCTAssertNil(layer.state.commentDrafts.threads["T"])
  }

  /// 保存が通らなければ、失敗の文が出て、編集の書きかけと欄が残る。「取り消す」で欄が消える。
  func testAFailedSaveKeepsTheEditAndCancelRemovesIt() throws {
    let remote = Remote()
    remote.threads = [editableThread(pending: false)]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    zone.zone(.pressed(PrCommentControl.edit(comment: "own")))
    let editor = try XCTUnwrap(zone.editors["own"]?.composer)
    surface.replaceText(of: editor.field, with: "直した本文")
    remote.failure = .unreachable

    zone.zone(.pressed(PrCommentControl.save(comment: "own")))
    pumpMain(until: { zone.failure != nil }, "失敗の文が出る")
    XCTAssertEqual(layer.state.commentDrafts.threads["T"]?.edits["own"]?.body, "直した本文")
    XCTAssertNotNil(zone.editors["own"])

    zone.zone(.pressed(PrCommentControl.cancelEdit(comment: "own")))
    XCTAssertTrue(zone.editors.isEmpty)
    XCTAssertNil(layer.state.commentDrafts.threads["T"])
  }

  /// 未送信のコメントの削除は、押すとそのまま書く。送信済みのコメントの削除は、確認を求め、確定すると書く。
  func testDeletingAsksForConfirmationOnlyForSubmittedComments() throws {
    let remote = Remote()
    remote.threads = [editableThread(pending: true)]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    var confirmations: [(EditorConfirmContent, () -> Void)] = []
    layer.onConfirm = { confirmations.append(($0, $1)) }

    zone.zone(.pressed(PrCommentControl.delete(comment: "own")))
    XCTAssertEqual(remote.writes, [.deleteComment("own")], "未送信のコメントは確認なし")
    XCTAssertTrue(confirmations.isEmpty)

    remote.threads = [editableThread(pending: false)]
    layer.state.reload()
    pumpMain(
      until: {
        guard case .thread(let thread) = zone.subject else { return false }
        return thread.comments.first?.isPending == false && !zone.isWriting
      }, "送信済みのコメントとして読み直す")
    zone.zone(.pressed(PrCommentControl.delete(comment: "own")))
    XCTAssertEqual(remote.writes.count, 1, "確定するまで書かない")
    XCTAssertEqual(confirmations.count, 1)
    XCTAssertTrue(
      [Language.ja, .en].map { L10n.string(.editorPrCommentDeleteTitle, $0) }
        .contains(confirmations.first?.0.title ?? ""))
    confirmations.first?.1()
    XCTAssertEqual(remote.writes, [.deleteComment("own"), .deleteComment("own")])
  }

  /// 自分の未送信のコメント 1 つだけのスレッドは、畳んで 1 行の札で出る（押せる場所は、札の全体と「編集」「削除」）。札の
  /// 「編集」でカードに替わって入力欄に焦点が入り、「取り消す」で札に戻る——選んだ姿（畳む）は変わらない。札を押すと開いた
  /// スレッドになり、「折りたたむ」で札に戻る。コメントが増えて札の条件を外れたら、開いた姿になる。
  func testAnOwnPendingCommentIsABannerThatBecomesACardWhileEditing() throws {
    let own = GitHubPullRequestReview.Comment(
      id: "own", author: "you", body: "本文", createdAt: Date(timeIntervalSince1970: 100),
      isPending: true, canEdit: true, canDelete: true)
    let thread = { (comments: [GitHubPullRequestReview.Comment]) in
      GitHubPullRequestReview.Thread(
        id: "T", path: "a.txt", lines: .at(.new, 3), isResolved: false, canReply: true,
        canResolve: true, canUnresolve: false, comments: comments)
    }
    let remote = Remote()
    remote.threads = [thread([own])]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    let banner: Set<PrCommentControl> = [.expand, .edit(comment: "own"), .delete(comment: "own")]
    XCTAssertTrue(zone.isCollapsed, "初めて見るときに畳んで出す")
    XCTAssertEqual(Set(controls(of: zone)), banner)

    zone.zone(.pressed(PrCommentControl.edit(comment: "own")))
    let editor = try XCTUnwrap(zone.editors["own"]?.composer)
    XCTAssertTrue(zone.isCollapsed, "編集を始めても、選んだ姿は変わらない")
    XCTAssertEqual(
      Set(controls(of: zone)), [.delete(comment: "own"), .cancelEdit(comment: "own")],
      "カード: 頭の「削除」と「取り消す」（直していない間は保存できない）")
    XCTAssertEqual(surface.primary, .field(editor.field.id), "カードの入力欄に焦点が入る")

    zone.zone(.pressed(PrCommentControl.cancelEdit(comment: "own")))
    XCTAssertEqual(Set(controls(of: zone)), banner, "札に戻る")

    zone.zone(.pressed(PrCommentControl.expand))
    XCTAssertFalse(zone.isCollapsed)
    XCTAssertTrue(controls(of: zone).contains(.collapse))
    XCTAssertTrue(controls(of: zone).contains(.edit(comment: "own")), "開いたスレッドのコメントの行にも出る")
    zone.zone(.pressed(PrCommentControl.collapse))
    XCTAssertEqual(Set(controls(of: zone)), banner, "「折りたたむ」で札に戻る")

    let reply = GitHubPullRequestReview.Comment(
      id: "theirs", author: "octocat", body: "返信", createdAt: Date(timeIntervalSince1970: 200),
      isPending: false)
    remote.threads = [thread([own, reply])]
    layer.state.reload()
    pumpMain(until: { !zone.isCollapsed }, "札の条件を外れたスレッドは、開いた姿になる")
  }
}
