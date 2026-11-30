import AppKit
import OrbeEditorCore

/// スレッドと新しいコメントの欄の押せる場所。
enum PrCommentControl: Hashable {
  /// 頭の「解決」「解決を取り消す」。
  case resolve
  /// 頭の「折りたたむ」「展開」。
  case collapse
  /// 「レビューに追加」。
  case add
  /// 「解決して返信」。
  case resolveReply
  /// 新しいコメントの欄の「キャンセル」。
  case cancel
  /// コメントの「編集」。
  case edit(comment: String)
  /// コメントの「削除」。
  case delete(comment: String)
  /// 編集の欄の「保存」。
  case save(comment: String)
  /// 編集の欄の「キャンセル」。
  case cancelEdit(comment: String)
  /// 1 行の札の全体（開く）。
  case expand
  /// 本文のリンク（コメントの id と、そのコメントの本文の層の中の通し番号）。
  case link(comment: String, index: Int)
}

/// diff の行の下に置く、スレッド 1 つか新しいコメントの欄 1 つの絵の差し込み。中身（スレッドの値・書き込みの最中か・失敗の文・
/// 畳むを選んでいるか・編集の欄）は載せる層が置き、ホバーは面からの知らせ（`zone(_:)`）で自分が持つ。どれも変われば描き直させる。絵は
/// `PrCommentPicture` が中身と幅から組む。コメントの本文の層は裏で組み、幅ごとに覚える（→ `PrCommentBodies`）——描き直しは
/// 本文の層を同じ参照のまま絵に置くので、面は本文の層を写し直さない。本文を打つ入力欄は欄の部品（`PrCommentComposer`）が持つ
/// ——返信か新しいコメントの欄 1 つ（`composer`）と、編集しているコメントごとの欄（`editors`）。載せる層が、欄の本文を PR ごとの
/// 書きかけと同期する（→ `PrCommentLayer+Drafts`）。
@MainActor
final class PrCommentZone: SurfaceZone {
  enum Subject: Equatable {
    case thread(GitHubPullRequestReview.Thread)
    /// 新しいコメントの欄（書きかけの通し番号）。
    case draft(Int)
  }

  /// 編集の欄——欄の部品と、編集しているコメントの最後に読めた値。
  struct Editor {
    let composer: PrCommentComposer
    var comment: GitHubPullRequestReview.Comment
  }

  /// 返信欄か、新しいコメントの欄。
  let composer: PrCommentComposer
  /// コメントの id → 編集の欄（載せる層が、PR ごとの編集の書きかけに合わせて出し入れする → `setEdits`）。
  private(set) var editors: [String: Editor] = [:]
  private(set) var subject: Subject
  /// 付いた行の範囲。
  var lines: GitHubLineRange {
    didSet { if lines != oldValue { redraw() } }
  }
  /// 描き直させる面（並びに置いた面。並びを置くたびに載せる層が置き直し、入力欄の主もその層が運ぶ）。
  weak var surface: (any TextSurface)?
  /// 押せる場所が押された。
  var onPress: (PrCommentZone, PrCommentControl) -> Void = { _, _ in }
  /// 絵の中の入力欄が主になった・外れた。
  var onFieldFocus: (PrCommentZone, PrCommentComposer, Bool) -> Void = { _, _, _ in }
  /// 人が返信欄か新しいコメントの欄の本文を変えた（`setText` で置いた本文は知らせない）。
  var onTextChange: (PrCommentZone) -> Void = { _ in }
  /// 人がコメント（id）の編集の欄の本文を変えた。
  var onEditChange: (PrCommentZone, String) -> Void = { _, _ in }

  /// 畳むを選んでいる。絵の姿は、この値と、編集の欄が在るかどうかから決まる（→ `form(of:)`）。
  var isCollapsed = false {
    didSet { if isCollapsed != oldValue { redraw() } }
  }
  /// 書き込みの最中（ボタンと欄を押せない姿にする）。
  var isWriting = false {
    didSet { if isWriting != oldValue { redraw() } }
  }
  /// 最後の書き込みの失敗の文（次の書き込みを始めたら消す）。1 行の札には文を出す所が無いので、札になっている間に
  /// 失敗の文が置かれたら、開いた姿にする。
  var failure: String? {
    didSet {
      guard failure != oldValue else { return }
      if failure != nil, case .thread(let thread) = subject, case .banner = form(of: thread) {
        isCollapsed = false
      }
      redraw()
    }
  }
  /// 欄の下に出す、置き場所の文（無ければ nil）。
  var notice: PrCommentNotice? {
    didSet { if notice != oldValue { redraw() } }
  }
  /// 欄の行を新しい版へ移している（書き込みのボタンを押せない姿にする）。
  var isLineMoving = false {
    didSet { if isLineMoving != oldValue { redraw() } }
  }
  /// 書き込める——欄の行を移している最中でなく、置き場所の文が書き込みを止めるもの（行が現在の diff に無い・スレッドが
  /// 削除された）でない。
  var canSend: Bool { !isLineMoving && notice?.stopsWriting != true }
  /// スレッドの最初のコメントの時刻（同じ所のスレッドの並び順。欄なら最も古い）。
  var firstCommentTime: Date {
    guard case .thread(let thread) = subject else { return .distantPast }
    return thread.comments.first?.createdAt ?? .distantPast
  }
  var language: Language = .systemDefault {
    didSet { if language != oldValue { redraw() } }
  }
  /// 提案の段の最初の行の番号——付いた行の範囲の始まりの行。新しい側の行に付いていなければ（古い側の行・側をまたぐ範囲）
  /// nil。
  private var suggestionLine: Int? {
    let start = lines.start ?? lines.end
    return start.side == .new && lines.end.side == .new ? start.line : nil
  }
  private(set) var hovered: PrCommentControl?
  /// 最後に組んだ絵のリンクの行き先（コメントの id → 本文の層の中の通し番号 → URL）。
  private var links: [String: [Int: URL]] = [:]
  /// 最後に組んだ開いた絵の、コメントごとの縦の範囲（コメントの id → 絵の座標の上端〜下端。ほかの姿の絵・欄なら空）。
  private(set) var commentSpans: [String: Range<CGFloat>] = [:]
  /// 最後に組んだ絵の高さ。
  private(set) var pictureHeight: CGFloat = 0
  /// 本文を裏で組み終えて描き直した。
  var onTypeset: (PrCommentZone) -> Void = { _ in }
  private let bodies = PrCommentBodies()

  /// 返信欄か新しいコメントの欄の本文の初期値を `text` にする。
  init(subject: Subject, lines: GitHubLineRange, fieldID: String, text: String = "") {
    self.subject = subject
    self.lines = lines
    composer = PrCommentComposer(fieldID: fieldID, text: text, style: PrCommentStyle.field)
    wire(composer, editing: nil)
    bodies.done = { [weak self] in
      guard let self else { return }
      redraw()
      onTypeset(self)
    }
  }

  /// 欄の部品 `composer` の知らせを結ぶ（`comment` は、編集の欄なら編集しているコメントの id）。
  private func wire(_ composer: PrCommentComposer, editing comment: String?) {
    composer.onShapeChange = { [weak self] in self?.redraw() }
    composer.onFocus = { [weak self] composer, primary in
      guard let self else { return }
      redraw()
      onFieldFocus(self, composer, primary)
    }
    composer.onTextChange = { [weak self] _ in
      guard let self else { return }
      if let comment { onEditChange(self, comment) } else { onTextChange(self) }
    }
    composer.onSubmit = { [weak self] _ in
      guard let self else { return }
      onPress(self, comment.map { .save(comment: $0) } ?? .add)
    }
  }

  /// スレッドの値を置き換える（中身が変われば描き直す）。1 行の札になるスレッドが、その条件を外れたら（未送信でなくなった・
  /// コメントが増えた）、開いた姿にする——送ったコメントのスレッドを、畳んだ頭の帯で残さない。
  func update(_ subject: Subject) {
    guard subject != self.subject else { return }
    let wasBanner = isBanner
    self.subject = subject
    if wasBanner, !isBanner { isCollapsed = false }
    redraw()
  }

  /// 1 行の札になるスレッドか——コメントが 1 つで、それが未送信で、自分のもの（編集か削除ができる）。
  static func isBanner(_ thread: GitHubPullRequestReview.Thread) -> Bool {
    guard thread.comments.count == 1, let comment = thread.comments.first else { return false }
    return comment.isPending && (comment.canEdit || comment.canDelete)
  }

  private var isBanner: Bool {
    guard case .thread(let thread) = subject else { return false }
    return Self.isBanner(thread)
  }

  /// 畳むを選ぶと姿が変わる。編集の欄が在る、札にならないスレッドは、畳むを選んでも開いた姿のまま（→ `form(of:)`）なので、
  /// 「折りたたむ」を押せない姿にする。
  private var canCollapse: Bool { editors.isEmpty || isBanner }

  /// スレッドの絵の姿。
  private enum Form {
    /// 1 行の札（自分の未送信のコメント 1 つだけのスレッドの、畳んだ姿）。
    case banner(GitHubPullRequestReview.Comment)
    /// カード（同じスレッドを畳んだまま、編集している姿）。
    case card(GitHubPullRequestReview.Comment, PrCommentComposer)
    /// 畳んだ頭の帯。
    case collapsed
    case expanded
  }

  /// スレッド `thread` の絵の姿——畳むを選んでいるかどうかと、編集の欄が在るかどうかから決める。畳むを選んでいて編集の欄が無ければ、畳んだ
  /// 姿（1 行の札になるスレッドは札、ほかは頭の帯）。畳むを選んでいて編集の欄が在れば、札になるスレッドはカード、ほかは開いた
  /// 姿（畳んだ頭の帯には入力欄を置けない）。開くを選んでいれば、開いた姿。
  private func form(of thread: GitHubPullRequestReview.Thread) -> Form {
    guard isCollapsed else { return .expanded }
    let own = Self.isBanner(thread) ? thread.comments.first : nil
    if editors.isEmpty { return own.map { .banner($0) } ?? .collapsed }
    if let own, let editor = editors[own.id] { return .card(own, editor.composer) }
    return .expanded
  }

  /// 編集の欄を、編集の書きかけ `edits`（コメントの id ごと）に合わせる——無い欄は書きかけの本文で作り、在る欄には本文と
  /// コメントの値を置き、書きかけの無くなった欄は外す。欄の本文は置くだけで、書きかけへは書き戻さない。比較元の本文を
  /// 作るのは、欄を作るときと、コメントの値が変わったときだけ（打鍵のたびの配り直しで、本文の全部をたどらない）。
  func setEdits(_ edits: [String: PullRequestState.EditDraft]) {
    var changed = false
    for id in Array(editors.keys) where edits[id] == nil {
      editors[id] = nil
      changed = true
    }
    for (id, edit) in edits {
      if let editor = editors[id] {
        editor.composer.setText(edit.body, on: surface)
        if editor.comment != edit.comment {
          editor.composer.original = PullRequestState.editableBody(edit.comment.body)
          editors[id]?.comment = edit.comment
          changed = true
        }
      } else {
        let composer = PrCommentComposer(
          fieldID: "edit:\(id)", text: edit.body,
          original: PullRequestState.editableBody(edit.comment.body),
          style: PrCommentStyle.editField)
        wire(composer, editing: id)
        editors[id] = Editor(composer: composer, comment: edit.comment)
        changed = true
      }
    }
    if changed { redraw() }
  }

  /// 本文を裏で組んでいる（覚えから絵を組めるようになるまで、仮の絵を返す）。
  var isTypesetting: Bool { bodies.isTypesetting }

  /// 絵の中の入力欄のうち、主の入力欄を持つ欄の部品（どの入力欄も主でなければ nil）。
  var primaryComposer: PrCommentComposer? {
    composer.isPrimary ? composer : editors.values.first(where: \.composer.isPrimary)?.composer
  }

  /// 欄の部品 `composer` が、この絵の欄（返信欄か新しいコメントの欄・編集の欄）か。
  func holds(_ composer: PrCommentComposer) -> Bool {
    composer === self.composer || editors.values.contains { $0.composer === composer }
  }

  /// スレッドの絵なら、そのスレッドの id。
  var threadID: String? {
    guard case .thread(let thread) = subject else { return nil }
    return thread.id
  }

  /// 新しいコメントの欄なら、その書きかけの通し番号。
  var draftSerial: Int? {
    guard case .draft(let serial) = subject else { return nil }
    return serial
  }

  func redraw() {
    surface?.redrawZone(self)
  }

  // MARK: - 絵の差し込み

  func zone(_ event: ZoneEvent) {
    switch event {
    case .entered(let id):
      hovered = id.base as? PrCommentControl
      redraw()
    case .exited(let id) where hovered == id.base as? PrCommentControl:
      hovered = nil
      redraw()
    case .pressed(let id):
      guard let control = id.base as? PrCommentControl else { return }
      if case .link(let comment, let index) = control {
        if let url = links[comment]?[index] { NSWorkspace.shared.open(url) }
        return
      }
      onPress(self, control)
    default: return
    }
  }

  func picture(width: CGFloat) -> ZonePicture {
    let state = PrCommentPicture.State(
      lines: lines, hovered: hovered, isWriting: isWriting, failure: failure, notice: notice,
      canSend: canSend, canCollapse: canCollapse, language: language)
    let composed: PrCommentPicture.Composed
    switch subject {
    case .draft:
      composed = PrCommentPicture.draft(composer, state, width: width)
    case .thread(let thread):
      switch form(of: thread) {
      case .banner(let comment):
        composed = PrCommentPicture.banner(comment, state, width: width)
      case .card(let comment, let editor):
        composed = PrCommentPicture.card(comment, editor, state, width: width)
      case .collapsed:
        composed = PrCommentPicture.collapsed(thread, state, width: width)
      case .expanded:
        let bodies = bodies.bodies(
          thread.comments.map { ($0.id, $0.body) },
          suggestion: .init(line: suggestionLine, language: language),
          width: PrCommentPicture.bodyWidth(width))
        composed = PrCommentPicture.expanded(
          thread, entries: entries(of: thread, bodies: bodies), composer: composer, state,
          width: width)
      }
    }
    links = composed.links
    commentSpans = composed.comments
    pictureHeight = composed.picture.height
    return composed.picture
  }

  /// 開いたスレッド `thread` の絵に並べるコメント——読めたコメントの列（組んだ本文の層 `bodies` を付ける）に、編集の欄が
  /// 残っている、GitHub から消えたコメントを、時刻の順の位置へ足したもの。
  private func entries(
    of thread: GitHubPullRequestReview.Thread, bodies: [String: PrCommentBody]
  ) -> [PrCommentPicture.Entry] {
    var entries = thread.comments.map {
      PrCommentPicture.Entry(
        comment: $0, body: bodies[$0.id], editing: editors[$0.id]?.composer, isGone: false)
    }
    guard !editors.isEmpty else { return entries }
    let read = Set(thread.comments.map(\.id))
    let gone = editors.values.filter { !read.contains($0.comment.id) }
      .sorted { ($0.comment.createdAt, $0.comment.id) < ($1.comment.createdAt, $1.comment.id) }
    for editor in gone {
      let index =
        entries.firstIndex { $0.comment.createdAt > editor.comment.createdAt } ?? entries.endIndex
      entries.insert(
        PrCommentPicture.Entry(comment: editor.comment, editing: editor.composer, isGone: true),
        at: index)
    }
    return entries
  }
}

/// 行を追う欄の下に出す、置き場所の文。
enum PrCommentNotice: Equatable {
  /// 新しいコメントの欄の行が現在の diff に無い（送れない）。
  case lineGone
  /// スレッドが現在の diff の行に付いていない（返信・解決・編集・削除は送れる。行を渡さないので GitHub は受ける）。
  case detached
  /// スレッドが GitHub から削除された（送れない）。
  case deleted

  /// 書き込みを止める。
  var stopsWriting: Bool { self != .detached }

  var key: L10nKey {
    switch self {
    case .lineGone: .editorPrThreadLineGone
    case .detached: .editorPrThreadDetached
    case .deleted: .editorPrThreadDeleted
    }
  }
}
