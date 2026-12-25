import AppKit
import OrbeEditorCore

enum PrCommentControl: Hashable {
  case resolve
  case collapse
  case add
  case reply(GitHubReplyDelivery, resolve: Bool)
  case cancel
  case edit(comment: String)
  case delete(comment: String)
  case save(comment: String)
  case cancelEdit(comment: String)
  case expand
  case link(comment: String, index: Int)
}

@MainActor
final class PrCommentZone: SurfaceZone {
  enum Subject: Equatable {
    case thread(GitHubPullRequestReview.Thread)
    case draft(Int)
  }

  struct Editor {
    let composer: PrCommentComposer
    var comment: GitHubPullRequestReview.Comment
  }

  let composer: PrCommentComposer
  private(set) var editors: [String: Editor] = [:]
  private(set) var subject: Subject
  var lines: GitHubLineRange {
    didSet { if lines != oldValue { redraw() } }
  }
  weak var surface: (any TextSurface)?
  var onPress: (PrCommentZone, PrCommentControl) -> Void = { _, _ in }
  var onFieldFocus: (PrCommentZone, PrCommentComposer, Bool) -> Void = { _, _, _ in }
  var onTextChange: (PrCommentZone) -> Void = { _ in }
  var onEditChange: (PrCommentZone, String) -> Void = { _, _ in }
  var onMenu: (PrCommentMenuTarget) -> NSMenu? = { _ in nil }

  var isCollapsed = false {
    didSet { if isCollapsed != oldValue { redraw() } }
  }
  var isHighlighted = false {
    didSet { if isHighlighted != oldValue { redraw() } }
  }
  var isWriting = false {
    didSet { if isWriting != oldValue { redraw() } }
  }
  var band: PrCommentBand? {
    didSet {
      guard band != oldValue else { return }
      if band != nil { isCollapsed = false }
      redraw()
    }
  }
  var pendingReview: PullRequestState.KnownPendingReview? {
    didSet { if pendingReview != oldValue { redraw() } }
  }
  var route: PrReplyRoute { PrReplyRoute(pendingReview) }
  var sendingReply: PrCommentControl? {
    didSet { if sendingReply != oldValue { redraw() } }
  }
  var notice: PrCommentNotice? {
    didSet { if notice != oldValue { redraw() } }
  }
  var isLineMoving = false {
    didSet { if isLineMoving != oldValue { redraw() } }
  }
  var canSend: Bool { !isLineMoving && notice?.stopsWriting != true }
  var firstCommentTime: Date {
    guard case .thread(let thread) = subject else { return .distantPast }
    return thread.comments.first?.createdAt ?? .distantPast
  }
  var language: Language = .systemDefault {
    didSet { if language != oldValue { redraw() } }
  }
  private var suggestionLine: Int? {
    let start = lines.start ?? lines.end
    return start.side == .new && lines.end.side == .new ? start.line : nil
  }
  private(set) var hovered: PrCommentControl?
  private var links: [String: [Int: URL]] = [:]
  private(set) var boxSpan: Range<CGFloat> = 0..<0
  private(set) var commentSpans: [String: Range<CGFloat>] = [:]
  private(set) var pictureHeight: CGFloat = 0
  var onTypeset: (PrCommentZone) -> Void = { _ in }
  private let bodies = PrCommentBodies()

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
      onPress(self, submission(editing: comment))
    }
  }

  private func submission(editing comment: String?) -> PrCommentControl {
    if let comment { return .save(comment: comment) }
    guard case .thread = subject else { return .add }
    return .reply(route.delivery, resolve: false)
  }

  func update(_ subject: Subject) {
    guard subject != self.subject else { return }
    self.subject = subject
    redraw()
  }

  private var canCollapse: Bool { editors.isEmpty }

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

  var isTypesetting: Bool { bodies.isTypesetting }

  var primaryComposer: PrCommentComposer? {
    composer.isPrimary ? composer : editors.values.first(where: \.composer.isPrimary)?.composer
  }

  func holds(_ composer: PrCommentComposer) -> Bool {
    composer === self.composer || editors.values.contains { $0.composer === composer }
  }

  var threadID: String? {
    guard case .thread(let thread) = subject else { return nil }
    return thread.id
  }

  var draftSerial: Int? {
    guard case .draft(let serial) = subject else { return nil }
    return serial
  }

  var target: PullRequestState.ReviewTarget {
    switch subject {
    case .thread(let thread): .thread(thread.id)
    case .draft(let serial): .comment(serial)
    }
  }

  func redraw() {
    surface?.redrawZone(self)
  }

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
      lines: lines, hovered: hovered, isHighlighted: isHighlighted, isWriting: isWriting,
      band: band, notice: notice,
      route: route, sendingReply: isWriting ? sendingReply : nil, canSend: canSend,
      canCollapse: canCollapse, language: language)
    let composed: PrCommentPicture.Composed
    switch subject {
    case .draft:
      composed = PrCommentPicture.draft(composer, state, width: width)
    case .thread(let thread) where isCollapsed && canCollapse:
      composed = PrCommentPicture.collapsed(thread, state, width: width)
    case .thread(let thread):
      let bodies = bodies.bodies(
        thread.comments.map { ($0.id, $0.body) },
        suggestion: .init(line: suggestionLine, language: language),
        width: PrCommentPicture.bodyWidth(width))
      composed = PrCommentPicture.expanded(
        thread, entries: entries(of: thread, bodies: bodies), composer: composer, state,
        width: width)
    }
    links = composed.links
    boxSpan = composed.box
    commentSpans = composed.comments
    pictureHeight = composed.picture.height
    return composed.picture
  }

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

enum PrReplyRoute: Equatable {
  case publish
  case pendingReview(comments: Int?)

  init(_ pendingReview: PullRequestState.KnownPendingReview?) {
    self = pendingReview.map { .pendingReview(comments: $0.comments) } ?? .publish
  }

  var delivery: GitHubReplyDelivery {
    switch self {
    case .publish: .published
    case .pendingReview: .toPendingReview
    }
  }
}

enum PrCommentBand: Equatable {
  case failure(String)
  case conflict
}

enum PrCommentNotice: Equatable {
  case lineGone
  case detached
  case deleted

  var stopsWriting: Bool { self != .detached }

  var key: L10nKey {
    switch self {
    case .lineGone: .editorPrThreadLineGone
    case .detached: .editorPrThreadDetached
    case .deleted: .editorPrThreadDeleted
    }
  }
}
