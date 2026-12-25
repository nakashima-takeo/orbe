import AppKit
import OrbeEditorCore

@MainActor
enum PrCommentPicture {
  struct State {
    let lines: GitHubLineRange
    let hovered: PrCommentControl?
    let isHighlighted: Bool
    let isWriting: Bool
    let band: PrCommentBand?
    let notice: PrCommentNotice?
    let route: PrReplyRoute
    let sendingReply: PrCommentControl?
    let canSend: Bool
    let canCollapse: Bool
    let language: Language
  }

  struct Entry {
    let comment: GitHubPullRequestReview.Comment
    var body: PrCommentBody?
    let editing: PrCommentComposer?
    let isGone: Bool
  }

  struct Composed {
    let picture: ZonePicture
    let box: Range<CGFloat>
    let links: [String: [Int: URL]]
    var comments: [String: Range<CGFloat>] = [:]
  }

  private typealias Size = Theme.Layout

  private static func box(_ width: CGFloat) -> CGRect {
    CGRect(
      x: 0, y: Size.editorPrThreadTop,
      width: min(
        Size.editorPrThreadMaxWidth,
        max(Size.editorPrThreadMinWidth, width - Size.editorPrThreadRight)),
      height: 0)
  }

  static func bodyWidth(_ width: CGFloat) -> CGFloat {
    bodyWidth(of: box(width))
  }

  static func bodyWidth(of frame: CGRect) -> CGFloat {
    frame.width - 2 - Size.editorPrThreadPadX * 2 - Size.editorPrThreadAvatar
      - Size.editorPrThreadAvatarGap
  }

  private static func composerSpan(of frame: CGRect) -> (left: CGFloat, width: CGFloat) {
    let left = frame.minX + 1 + Size.editorPrThreadPadX
    return (left, max(0, frame.maxX - 1 - Size.editorPrComposerRight - left))
  }

  static func expanded(
    _ thread: GitHubPullRequestReview.Thread, entries: [Entry], composer: PrCommentComposer,
    _ state: State, width: CGFloat
  ) -> Composed {
    var canvas = PrCommentCanvas(state: state)
    let frame = box(width)
    var y = frame.minY + 1
    header(thread, collapsed: false, in: frame, top: y, &canvas)
    y += Size.editorPrThreadHead + 1 + Size.editorPrThreadListTop
    var spans: [String: Range<CGFloat>] = [:]
    for (index, entry) in entries.enumerated() {
      if index > 0 { y += Size.editorPrThreadCommentGap }
      let top = y
      y += comment(entry, in: frame, top: y, &canvas)
      spans[entry.comment.id] = top..<y
    }
    y += Size.editorPrThreadListBottom
    if thread.canReply {
      let span = composerSpan(of: frame)
      y += Size.editorPrComposerTop
      y += block(
        composer, replyBlock(thread, composer, state), at: CGPoint(x: span.left, y: y),
        width: span.width, &canvas)
      y += Size.editorPrComposerBottom
    }
    y += notice(in: frame, top: y, &canvas)
    y += band(in: frame, top: y, &canvas)
    var composed = canvas.finish(frame, bottom: y + 1, headLine: true)
    composed.comments = spans
    return composed
  }

  private static func replyBlock(
    _ thread: GitHubPullRequestReview.Thread, _ composer: PrCommentComposer, _ state: State
  ) -> Block {
    let enabled = composer.hasText && !state.isWriting && state.canSend
    let resolves = !thread.isResolved && thread.canResolve
    var buttons: [PrComposerButton] = []
    let hint: PrComposerHint?
    let placeholder: L10nKey
    switch state.route {
    case .publish:
      if resolves {
        buttons.append(
          .init(.reply(.published, resolve: true), .editorPrThreadReplyResolve, .plain, enabled))
      }
      buttons.append(
        .init(.reply(.toPendingReview, resolve: false), .editorPrThreadAdd, .secondary, enabled))
      buttons.append(
        .init(.reply(.published, resolve: false), .editorPrThreadReply, .primary, enabled))
      hint = composer.hasText ? .publish : nil
      placeholder = .editorPrThreadPublishPlaceholder
    case .pendingReview(let comments):
      if resolves {
        buttons.append(
          .init(
            .reply(.toPendingReview, resolve: true), .editorPrThreadAddResolve, .plain, enabled))
      }
      buttons.append(
        .init(.reply(.toPendingReview, resolve: false), .editorPrThreadAdd, .primary, enabled))
      hint = .pendingReview(comments: comments)
      placeholder = .editorPrThreadPendingPlaceholder
    }
    return Block(
      placeholder: placeholder, hint: hint, buttons: buttons,
      opens: composer.isPrimary || composer.hasText || state.band != nil)
  }

  static func collapsed(_ thread: GitHubPullRequestReview.Thread, _ state: State, width: CGFloat)
    -> Composed
  {
    var canvas = PrCommentCanvas(state: state)
    let frame = box(width)
    let top = frame.minY + 1
    let right = header(thread, collapsed: true, in: frame, top: top, &canvas)
    if let first = thread.comments.first {
      let font = Theme.Typography.editorPrThreadHead
      let left =
        frame.minX + 1 + Size.editorPrThreadPadX
        + PrCommentStyle.width(lineLabel(state), font) + Size.editorPrThreadGap
      let summary = [first.author, firstLine(first.body)].compactMap { $0 }.joined(separator: " ")
      if let text = fitted(summary, font: font, width: right - Size.editorPrThreadGap - left) {
        canvas.label(
          text, font: font, color: Theme.Color.editorMuted, x: left,
          baseline: PrCommentStyle.baseline(top: top, height: Size.editorPrThreadHead, font: font))
      }
    }
    return canvas.finish(frame, bottom: top + Size.editorPrThreadHead + 1, headLine: false)
  }

  static func draft(_ composer: PrCommentComposer, _ state: State, width: CGFloat) -> Composed {
    var canvas = PrCommentCanvas(state: state)
    let frame = box(width)
    var y = frame.minY + 1
    if state.lines.start != nil {
      let font = Theme.Typography.editorPrThreadHead
      canvas.label(
        draftLabel(state), font: font, color: Theme.Color.accentBright,
        x: frame.minX + 1 + Size.editorPrThreadPadX,
        baseline: PrCommentStyle.baseline(top: y, height: Size.editorPrThreadHead, font: font))
      y += Size.editorPrThreadHead + Size.editorPrComposerTop
    } else {
      y += Size.editorPrComposerBottom
    }
    let span = composerSpan(of: frame)
    let block = Block(
      placeholder: .editorPrDraftPlaceholder, hint: nil,
      buttons: [
        .init(.cancel, .commonCancel, .plain, !state.isWriting),
        .init(
          .add, .editorPrThreadAdd, .primary,
          !state.isWriting && state.canSend && composer.hasText),
      ], opens: true)
    y += self.block(composer, block, at: CGPoint(x: span.left, y: y), width: span.width, &canvas)
    y += Size.editorPrComposerBottom
    y += notice(in: frame, top: y, &canvas)
    y += band(in: frame, top: y, &canvas)
    return canvas.finish(frame, bottom: y + 1, headLine: false)
  }

  static func lineLabel(_ state: State) -> String {
    guard state.lines.start != nil else {
      return L10n.format(.editorPrThreadLine, state.language, state.lines.end.line)
    }
    let (start, end) = lineNumbers(state.lines)
    return L10n.format(.editorPrThreadLines, state.language, start, end)
  }

  static func draftLabel(_ state: State) -> String {
    let (start, end) = lineNumbers(state.lines)
    return L10n.format(.editorPrDraftLines, state.language, start, end)
  }

  static func lineNumbers(_ lines: GitHubLineRange) -> (String, String) {
    let start = lines.start ?? lines.end
    guard start.side != lines.end.side else { return ("\(start.line)", "\(lines.end.line)") }
    let signed = { (line: GitHubLine) in (line.side == .old ? "−" : "+") + "\(line.line)" }
    return (signed(start), signed(lines.end))
  }

  static func initials(_ author: String?) -> String {
    guard let author, !author.isEmpty else { return "?" }
    return String(author.prefix(2))
  }

  nonisolated static func firstLine(_ body: String) -> String {
    guard let text = body.firstIndex(where: { !$0.isWhitespace }) else { return "" }
    let start =
      body[..<text].lastIndex(where: \.isNewline).map(body.index(after:)) ?? body.startIndex
    let line = body[start...].prefix(summaryLimit).prefix { !$0.isNewline }
    return String(String.UnicodeScalarView(line.unicodeScalars.prefix(summaryLimit)))
  }

  private nonisolated static let summaryLimit = 200

  static func fitted(_ string: String, font: NSFont, width: CGFloat) -> String? {
    let cut = truncated(string, font: font, width: width)
    return cut.isEmpty || cut == ellipsis ? nil : cut
  }

  static func truncated(_ string: String, font: NSFont, width: CGFloat) -> String {
    guard width > 0 else { return "" }
    let (source, capped) = capScalars(string)
    if !capped, PrCommentStyle.width(source, font) <= width { return source }
    return cuts.value(
      for: CutKey(text: PrCommentStyle.TextKey(source, font), width: width, capped: capped)
    ) {
      cut(source, font: font, width: width, capped: capped)
    }
  }

  private static let truncateScalarLimit = 1_024

  private static func capScalars(_ string: String) -> (text: String, capped: Bool) {
    let scalars = string.unicodeScalars
    guard
      let scalarEnd = scalars.index(
        scalars.startIndex, offsetBy: truncateScalarLimit, limitedBy: scalars.endIndex),
      scalarEnd < string.endIndex
    else { return (string, false) }
    var index = string.startIndex
    while index < scalarEnd {
      let next = string.index(after: index)
      if next > scalarEnd { break }
      index = next
    }
    return (String(string[..<index]), true)
  }

  private static func cut(_ string: String, font: NSFont, width: CGFloat, capped: Bool) -> String {
    guard PrCommentStyle.width(ellipsis, font) <= width else { return "" }
    let fits = { (end: String.Index) in
      PrCommentStyle.width(String(string[..<end]) + ellipsis, font) <= width
    }
    var ends = Array(string.indices)
    if capped { ends.append(string.endIndex) }
    guard !ends.isEmpty else { return "" }
    var low = 0
    var high = ends.count - 1
    while low < high {
      let mid = (low + high + 1) / 2
      if fits(ends[mid]) { low = mid } else { high = mid - 1 }
    }
    var best = low
    let slack = 4
    let upper = min(ends.count, best + 1 + slack)
    for next in (low + 1)..<upper where fits(ends[next]) { best = next }
    return String(string[..<ends[best]]) + ellipsis
  }

  private struct CutKey: Hashable {
    let text: PrCommentStyle.TextKey
    let width: CGFloat
    let capped: Bool
  }

  private static var cuts = RecentMemo<CutKey, String>(limit: 256)

  private static let ellipsis = "…"
}
