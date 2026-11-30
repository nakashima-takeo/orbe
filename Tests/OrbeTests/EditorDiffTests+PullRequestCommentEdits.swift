import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR の diff の、自分のコメントの編集と削除。PR の中身とレビューのやりとりは差し替えの構造体が答える。
///
/// 壊れると何が起きるか: 人のコメントに「編集」「削除」が出る。「編集」を押しても欄が出ない・焦点が入らない。直していない本文を
/// 保存できる。保存が通っても欄が残る・通らなかったのに書きかけが消える。送信済みのコメントが確認なしに消える。送信済みの
/// コメントの「削除」を押しても、確認が出ないので消せない。直している途中で diff を閉じて開き直すと、直した字が欄に出ない。
/// 直しているコメントが GitHub から消えると、直した字が画面から消え、編集をキャンセルできない。編集の欄が在って畳めない
/// スレッドの「折りたたむ」を押せて、保存やキャンセルの後に、選んでいない姿に替わる。札から頼んだ削除が通らなくても、失敗の
/// 文が出ない。送信したコメントが、「未送信」と書いた札のまま残る。push で置けなくなったスレッドのカードが、開いた姿に
/// 替わる。GitHub から消えたスレッドのコメントへ、編集の書きかけを保存として送る。自分の未送信のコメント 1 つだけの
/// スレッドが、初めて見るときに畳まれて出て、書いたコメントを読むのに開く手間が要る。
extension EditorDiffTests {
  /// 自分のコメント `own`（編集と削除ができる）。
  private func own(pending: Bool, body: String = "元の本文") -> GitHubPullRequestReview.Comment {
    .init(
      id: "own", author: "you", body: body, createdAt: Date(timeIntervalSince1970: 100),
      isPending: pending, canEdit: true, canDelete: true)
  }

  /// 人の返信 `theirs`。
  private var theirs: GitHubPullRequestReview.Comment {
    .init(
      id: "theirs", author: "octocat", body: "返信", createdAt: Date(timeIntervalSince1970: 200),
      isPending: false)
  }

  /// スレッド T（新しい側の行 `line`。nil なら、行を持たない）——コメントは `comments`。
  private func thread(_ comments: [GitHubPullRequestReview.Comment], line: Int? = 3)
    -> GitHubPullRequestReview.Thread
  {
    GitHubPullRequestReview.Thread(
      id: "T", path: "a.txt", lines: line.map { .at(.new, $0) }, isResolved: false,
      canReply: true, canResolve: true, canUnresolve: false, comments: comments)
  }

  /// スレッド T——自分のコメント `own` と、人の返信。
  func editableThread(pending: Bool, body: String = "元の本文") -> GitHubPullRequestReview.Thread {
    thread([own(pending: pending, body: body), theirs])
  }

  /// 絵の差し込み `zone` の今の絵の、押せる場所。
  func controls(of zone: PrCommentZone) -> [PrCommentControl] {
    zone.picture(width: 600).layers.flatMap { $0.layer.elements }.compactMap { element in
      guard case .button(let button) = element else { return nil }
      return button.id.base as? PrCommentControl
    }
  }

  /// 「編集」「削除」は自分のコメントにだけ出る。「編集」を押すと、編集の欄が出て、改行を LF に揃えた本文が入り、焦点も入る。その
  /// コメントの行は「削除」だけになる。直していない間と、空白と改行だけにした間は保存できず、直して ⌘↵ で本文の更新を書き、
  /// 通れば欄が消える。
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
    surface.replaceText(of: editor.field, with: " \n")
    XCTAssertFalse(controls(of: zone).contains(.save(comment: "own")), "空白と改行だけの間は保存できない")
    editor.field.didSubmit?(editor.field)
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

  /// 保存が通らなければ、失敗の文が出て、編集の書きかけと欄が残る。「キャンセル」で欄が消える。人の返信が付いたスレッドは、
  /// 編集の欄が在る間は畳めないので「折りたたむ」を押せず、欄が消えると押せる。
  func testAFailedSaveKeepsTheEditAndCancelRemovesIt() throws {
    let remote = Remote()
    remote.threads = [editableThread(pending: false)]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    zone.zone(.pressed(PrCommentControl.edit(comment: "own")))
    let editor = try XCTUnwrap(zone.editors["own"]?.composer)
    XCTAssertFalse(controls(of: zone).contains(.collapse), "編集の欄が在る間は「折りたたむ」を押せない")
    surface.replaceText(of: editor.field, with: "直した本文")
    remote.failure = .unreachable

    zone.zone(.pressed(PrCommentControl.save(comment: "own")))
    pumpMain(until: { zone.failure != nil }, "失敗の文が出る")
    XCTAssertEqual(layer.state.commentDrafts.threads["T"]?.edits["own"]?.body, "直した本文")
    XCTAssertNotNil(zone.editors["own"])

    zone.zone(.pressed(PrCommentControl.cancelEdit(comment: "own")))
    XCTAssertTrue(zone.editors.isEmpty)
    XCTAssertNil(layer.state.commentDrafts.threads["T"])
    XCTAssertTrue(controls(of: zone).contains(.collapse), "欄が消えると「折りたたむ」を押せる")
  }

  /// 1 行の札は、札から頼んだ削除が通らなければ、開いた姿になる（札には失敗の文を出す所が無い）。レビューを送信して
  /// コメントが未送信でなくなったときも、開いた姿になる（送ったコメントを、札で残さない）。
  func testABannerOpensWhenItsDeleteFailsOrItsCommentIsSubmitted() throws {
    let remote = Remote()
    remote.threads = [thread([own(pending: true)])]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    let banner: Set<PrCommentControl> = [.expand, .edit(comment: "own"), .delete(comment: "own")]
    zone.zone(.pressed(PrCommentControl.collapse))
    XCTAssertEqual(Set(controls(of: zone)), banner, "前提: 畳んで札にする")

    remote.failure = .unreachable
    zone.zone(.pressed(PrCommentControl.delete(comment: "own")))
    pumpMain(until: { zone.failure != nil }, "削除の失敗が届く")
    XCTAssertTrue(controls(of: zone).contains(.collapse), "開いた姿になる")

    zone.zone(.pressed(PrCommentControl.collapse))
    XCTAssertEqual(Set(controls(of: zone)), banner, "前提: 札に戻す")
    remote.threads = [thread([own(pending: false)])]
    layer.state.reload()
    pumpMain(
      until: { self.controls(of: zone).contains(.collapse) }, "未送信でなくなったスレッドは、開いた姿になる")
  }

  /// 畳んだまま編集している（カードの）、自分の未送信のコメント 1 つだけのスレッドが push で今の diff に置けなくなっても、カードの
  /// まま書きかけごと残り、行に付いていない旨を出したまま保存を送れる（本文の更新は行を渡さないので GitHub は受ける）。
  /// GitHub からスレッドが消えると、書きかけは残り、削除された旨を出して送れない姿になる。
  func testACardWithAnEditDraftStaysACardWhenItsThreadCannotBePlaced() throws {
    let remote = Remote()
    remote.threads = [thread([own(pending: true)])]
    let (diff, surface) = try commentedDiff(remote)
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    zone.zone(.pressed(PrCommentControl.collapse))
    zone.zone(.pressed(PrCommentControl.edit(comment: "own")))
    let editor = try XCTUnwrap(zone.editors["own"]?.composer)
    surface.replaceText(of: editor.field, with: "直しかけ")
    let card: Set<PrCommentControl> = [
      .delete(comment: "own"), .save(comment: "own"), .cancelEdit(comment: "own"),
    ]
    XCTAssertEqual(Set(controls(of: zone)), card, "前提: カードで出る")

    remote.threads = [thread([own(pending: true)], line: nil)]
    try push("one\ntwo\nTRES\nfour\n", remote, diff)
    let next = try engine(diff.newSurface)
    pumpMain(
      until: { next.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "置けなくなったスレッドが残る")
    XCTAssertEqual(zone.notice, .detached)
    XCTAssertEqual(Set(controls(of: zone)), card, "カードのまま")
    XCTAssertEqual(editor.text, "直しかけ")
    remote.failure = .unreachable
    zone.zone(.pressed(PrCommentControl.save(comment: "own")))
    XCTAssertEqual(
      remote.writes, [.updateComment("own", body: "直しかけ")], "行に付いていなくても保存は送る")
    pumpMain(until: { zone.failure != nil }, "前提: 保存が通らず、書きかけが残る")

    remote.threads = []
    try XCTUnwrap(diff.comments).state.reload()
    pumpMain(until: { zone.notice == .deleted }, "消えたスレッドの書きかけが残る")
    XCTAssertEqual(editor.text, "直しかけ")
    XCTAssertEqual(Set(controls(of: zone)), [.cancelEdit(comment: "own")], "カードのまま、送れない姿")
    editor.field.didSubmit?(editor.field)
    XCTAssertEqual(remote.writes.count, 1, "消えたスレッドへは書かない")
  }

  /// 未送信のコメントの削除は、押すとそのまま書く。送信済みのコメントの削除は、面の中の確認を出し、確定すると書く。
  func testDeletingAsksForConfirmationOnlyForSubmittedComments() throws {
    let remote = Remote()
    remote.threads = [editableThread(pending: true)]
    let (diff, tab) = try commentedTab(remote)
    let surface = try engine(diff.newSurface)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    let confirm = tab.group.view.editor.confirm

    zone.zone(.pressed(PrCommentControl.delete(comment: "own")))
    XCTAssertEqual(remote.writes, [.deleteComment("own")], "未送信のコメントは確認なし")
    XCTAssertFalse(confirm.isShown)

    remote.threads = [editableThread(pending: false)]
    layer.state.reload()
    pumpMain(
      until: {
        guard case .thread(let thread) = zone.subject else { return false }
        return thread.comments.first?.isPending == false && !zone.isWriting
      }, "送信済みのコメントとして読み直す")
    zone.zone(.pressed(PrCommentControl.delete(comment: "own")))
    XCTAssertEqual(remote.writes.count, 1, "確定するまで書かない")
    XCTAssertTrue(
      [Language.ja, .en].map { L10n.string(.editorPrCommentDeleteTitle, $0) }
        .contains(confirm.content?.title ?? ""), "面の中の確認が出る")
    confirm.confirm()
    XCTAssertEqual(remote.writes, [.deleteComment("own"), .deleteComment("own")])
  }

  /// 編集の書きかけは、diff を閉じて同じファイルを開き直すと、同じコメントの編集の欄に出る。自分の未送信のコメント 1 つだけの
  /// スレッドも、畳んで編集していたかに依らず、開いた姿で出る（畳むかどうかの選択は、diff を閉じると残らない）。
  func testAnEditDraftSurvivesClosingTheDiff() throws {
    let remote = Remote()
    remote.threads = [thread([own(pending: true)])]
    let (diff, tab) = try commentedTab(remote)
    let surface = try engine(diff.newSurface)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    zone.zone(.pressed(PrCommentControl.collapse))
    zone.zone(.pressed(PrCommentControl.edit(comment: "own")))
    surface.replaceText(of: try XCTUnwrap(zone.editors["own"]).composer.field, with: "直しかけ")
    XCTAssertFalse(controls(of: zone).contains(.collapse), "前提: 畳んだまま編集している（カード）")

    tab.group.editor.closeDiff(on: .pullRequest)
    let (reopened, _) = try open(layer.state, into: tab)
    let next = try XCTUnwrap(reopened.comments?.zone(thread: "T"))
    let nextSurface = try engine(reopened.newSurface)
    pumpMain(
      until: { nextSurface.rows.block(ofZone: ObjectIdentifier(next)) != nil },
      "開き直した diff にスレッドが置かれる")
    XCTAssertFalse(next === zone, "前提: 開き直した diff は別の絵の差し込みを持つ")
    XCTAssertEqual(next.editors["own"]?.composer.text, "直しかけ")
    let shown = Set(controls(of: next))
    XCTAssertTrue(
      shown.isSuperset(of: [
        .collapse, .delete(comment: "own"), .save(comment: "own"), .cancelEdit(comment: "own"),
      ]), "開いた姿: 頭の「折りたたむ」と、コメントの行の「削除」と、編集の欄の「保存」「キャンセル」")
  }

  /// スレッドは残り、編集しているコメントだけが GitHub から消えたら、編集の欄は直した字ごと残り、保存できない（⌘↵ も
  /// 受け付けない）。「キャンセル」で消える。
  func testAnEditOfACommentGoneFromGitHubStaysButCannotBeSaved() throws {
    let remote = Remote()
    remote.threads = [editableThread(pending: false)]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    zone.zone(.pressed(PrCommentControl.edit(comment: "own")))
    let editor = try XCTUnwrap(zone.editors["own"]?.composer)
    surface.replaceText(of: editor.field, with: "直しかけ")
    XCTAssertTrue(controls(of: zone).contains(.save(comment: "own")), "前提: 消える前は保存できる")

    remote.threads = [thread([theirs])]
    layer.state.reload()
    pumpMain(until: { zone.subject == .thread(self.thread([self.theirs])) }, "コメントが消えたスレッドを読み直す")
    XCTAssertEqual(zone.editors["own"]?.composer.text, "直しかけ")
    let shown = controls(of: zone)
    XCTAssertTrue(shown.contains(.cancelEdit(comment: "own")), "編集の欄は残る")
    XCTAssertFalse(shown.contains(.save(comment: "own")))
    XCTAssertFalse(shown.contains(.delete(comment: "own")))
    editor.field.didSubmit?(editor.field)
    XCTAssertEqual(remote.writes, [], "消えたコメントへは書かない")

    zone.zone(.pressed(PrCommentControl.cancelEdit(comment: "own")))
    XCTAssertTrue(zone.editors.isEmpty)
    XCTAssertNil(layer.state.commentDrafts.threads["T"])
  }

  /// 編集している間に、読み直しでコメントの本文が変わったら、編集の欄は、読み直した本文と比べる——欄の本文が読み直した
  /// 本文と同じなら保存できず、違えば保存できる。
  func testAnEditIsComparedWithTheBodyReadLast() throws {
    let remote = Remote()
    remote.threads = [editableThread(pending: false)]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    zone.zone(.pressed(PrCommentControl.edit(comment: "own")))
    let editor = try XCTUnwrap(zone.editors["own"]?.composer)
    surface.replaceText(of: editor.field, with: "ほかで直した本文")
    XCTAssertTrue(controls(of: zone).contains(.save(comment: "own")), "前提: 元の本文と違う間は保存できる")

    let changed = editableThread(pending: false, body: "ほかで直した本文")
    remote.threads = [changed]
    layer.state.reload()
    pumpMain(until: { zone.subject == .thread(changed) }, "本文が変わったスレッドを読み直す")
    XCTAssertFalse(controls(of: zone).contains(.save(comment: "own")), "読み直した本文と同じなら保存できない")
    surface.replaceText(of: editor.field, with: "さらに直した本文")
    XCTAssertTrue(controls(of: zone).contains(.save(comment: "own")))
  }

  /// 自分の未送信のコメント 1 つだけのスレッドは、初めて見るときに、開いた姿で出る（コメントの行の右に「編集」「削除」）。
  /// 「折りたたむ」で 1 行の札になる（押せる場所は、札の全体と「編集」「削除」）。札の「編集」でカードに替わって入力欄に
  /// 焦点が入り、「キャンセル」で札に戻る——選んだ姿（畳む）は変わらない。札を押すと開いたスレッドになる。コメントが増えて
  /// 札の条件を外れたら、開いた姿になる。
  func testAnOwnPendingCommentOpensAndCollapsesIntoABannerThatBecomesACardWhileEditing() throws {
    let remote = Remote()
    remote.threads = [thread([own(pending: true)])]
    let (diff, surface) = try commentedDiff(remote)
    let layer = try XCTUnwrap(diff.comments)
    let zone = try XCTUnwrap(layer.zone(thread: "T"))
    pumpMain(until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "スレッドが置かれる")
    XCTAssertFalse(zone.isCollapsed, "初めて見るときに開いて出す")
    XCTAssertTrue(
      Set(controls(of: zone)).isSuperset(of: [
        .collapse, .edit(comment: "own"), .delete(comment: "own"),
      ]), "開いたスレッドのコメントの行に「編集」「削除」が出る")

    let banner: Set<PrCommentControl> = [.expand, .edit(comment: "own"), .delete(comment: "own")]
    zone.zone(.pressed(PrCommentControl.collapse))
    XCTAssertEqual(Set(controls(of: zone)), banner, "「折りたたむ」で札になる")

    zone.zone(.pressed(PrCommentControl.edit(comment: "own")))
    let editor = try XCTUnwrap(zone.editors["own"]?.composer)
    XCTAssertTrue(zone.isCollapsed, "編集を始めても、選んだ姿は変わらない")
    XCTAssertEqual(
      Set(controls(of: zone)), [.delete(comment: "own"), .cancelEdit(comment: "own")],
      "カード: 頭の「削除」と「キャンセル」（直していない間は保存できない）")
    XCTAssertEqual(surface.primary, .field(editor.field.id), "カードの入力欄に焦点が入る")

    zone.zone(.pressed(PrCommentControl.cancelEdit(comment: "own")))
    XCTAssertEqual(Set(controls(of: zone)), banner, "札に戻る")

    zone.zone(.pressed(PrCommentControl.expand))
    XCTAssertFalse(zone.isCollapsed, "札を押すと開く")
    XCTAssertTrue(controls(of: zone).contains(.collapse))
    zone.zone(.pressed(PrCommentControl.collapse))
    XCTAssertEqual(Set(controls(of: zone)), banner, "前提: 札に戻す")

    remote.threads = [editableThread(pending: true)]
    layer.state.reload()
    pumpMain(until: { !zone.isCollapsed }, "札の条件を外れたスレッドは、開いた姿になる")
  }
}
