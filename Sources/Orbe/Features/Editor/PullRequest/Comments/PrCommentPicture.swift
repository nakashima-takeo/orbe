import AppKit
import OrbeEditorCore

/// スレッドと新しいコメントの欄の絵を組む（中身・状態・幅 → 絵の純関数）。
///
/// 箱は本文の区画の左端から始まり、右に 14、上に 6、下に 10 の空きを持つ（幅は 240〜680・角丸 9・枠 1・影 0 8 22）。開いた
/// スレッドは、頭（高さ 34 と下縁の線 1。「行 N」（範囲なら「行 N〜M」）・状態・「解決」。頭の行を押すと畳む）・コメントの列
/// （アバターの頭文字の円・書いた人と時刻と未送信の札・自分のコメントの「編集」「削除」・本文。編集しているコメントは、本文の
/// 代わりに編集の欄）・返信欄（欄のブロック → `PrCommentPicture+Composer`）・置き場所の文・帯。畳んだスレッドは頭だけで、
/// 「行 N」の後に最初のコメントの書いた人と本文の先頭 1 行を出す。新しいコメントの欄は、箱から頭とコメントの列を除いた形
/// （欄のブロック・置き場所の文・帯）で、範囲の欄だけ、箱の中の最初の行（頭と同じ高さ 34）に「N〜M 行にコメント」を出す。
/// 置き場所の文（→ `PrCommentNotice`）は帯の上に出す。畳んだ姿の頭は、開いた姿の頭と同じ所に同じ部品を置く（開け閉めで
/// 頭が動かない）。
@MainActor
enum PrCommentPicture {
  /// 中身の外の状態（付いた行の範囲・ホバー・強調・書き込みの最中・帯・置き場所の文・返信欄の届け先・送信中の返信のボタン・
  /// 書き込めるか・畳めるか・文言の言語）。入力欄ごとの状態（主か・字があるか）は、欄の部品（`PrCommentComposer`）から読む。
  struct State {
    let lines: GitHubLineRange
    let hovered: PrCommentControl?
    /// 見せるよう頼まれて強調している（箱の内側の枠・外側の輪・強い影）。
    let isHighlighted: Bool
    let isWriting: Bool
    let band: PrCommentBand?
    let notice: PrCommentNotice?
    let route: PrReplyRoute
    /// 書き込みの最中に、スピナーと送信中の字を出すボタン（無ければ nil）。
    let sendingReply: PrCommentControl?
    /// 書き込める（→ `PrCommentZone.canSend`）。
    let canSend: Bool
    /// 畳むを選ぶと姿が変わる（→ `PrCommentZone.canCollapse`）。
    let canCollapse: Bool
    let language: Language
  }

  /// 開いたスレッドに並べるコメント 1 件——コメントの値と、組んだ本文の層（まだ組んでいなければ nil）と、編集しているなら
  /// その欄の部品と、GitHub から消えたコメントか（編集の欄だけを残している）。
  struct Entry {
    let comment: GitHubPullRequestReview.Comment
    var body: PrCommentBody?
    let editing: PrCommentComposer?
    let isGone: Bool
  }

  /// 組んだ絵と、箱の横の範囲と、その絵のリンクの行き先（コメントの id → 本文の層の中の通し番号 → URL）と、開いた
  /// スレッドのコメントごとの縦の範囲（コメントの id → 絵の座標の上端〜下端）。
  struct Composed {
    let picture: ZonePicture
    let box: Range<CGFloat>
    let links: [String: [Int: URL]]
    var comments: [String: Range<CGFloat>] = [:]
  }

  private typealias Size = Theme.Layout

  /// 幅 `width`（本文の区画の幅）の箱の矩形（高さは 0）。
  private static func box(_ width: CGFloat) -> CGRect {
    CGRect(
      x: 0, y: Size.editorPrThreadTop,
      width: min(
        Size.editorPrThreadMaxWidth,
        max(Size.editorPrThreadMinWidth, width - Size.editorPrThreadRight)),
      height: 0)
  }

  /// 幅 `width` のスレッドの本文の幅（箱の枠と左右の余白、アバターとその後の空きを除く）。
  static func bodyWidth(_ width: CGFloat) -> CGFloat {
    bodyWidth(of: box(width))
  }

  /// 箱 `frame` の本文の幅。
  static func bodyWidth(of frame: CGRect) -> CGFloat {
    frame.width - 2 - Size.editorPrThreadPadX * 2 - Size.editorPrThreadAvatar
      - Size.editorPrThreadAvatarGap
  }

  /// 箱 `frame` の欄のブロックの左端と幅（左は箱の左右の余白 12、右は欄のブロックの余白 10）。
  private static func composerSpan(of frame: CGRect) -> (left: CGFloat, width: CGFloat) {
    let left = frame.minX + 1 + Size.editorPrThreadPadX
    return (left, max(0, frame.maxX - 1 - Size.editorPrComposerRight - left))
  }

  // MARK: - 開いたスレッド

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

  /// スレッド `thread` の返信欄のブロック——届け先ごとのプレースホルダ・案内・ボタン（字だけの「返信して解決」か「追加して
  /// 解決」は、解決できる未解決のスレッドにだけ出す）。ボタンは、字が在り、書き込みの最中でなく、書き込める間だけ押せる。
  /// 操作の段は、欄にフォーカスが在るか、字が在るか、帯が出ている間に開く。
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

  // MARK: - 畳んだスレッド

  /// 畳んだスレッド——頭だけ。頭の部品は、開いた姿の頭と同じ所に置き、「行 N」の後の空いている所に、最初のコメントの
  /// 書いた人と本文の先頭 1 行を出す（収まらなければ末尾を省くので、本文、書いた人の順に消える。1 字も入らなければ出さない）。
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

  // MARK: - 新しいコメントの欄

  /// 新しいコメントの欄——欄のブロック（「キャンセル」と主ボタンの「レビューに追加」。操作の段はいつも開く）。「レビューに
  /// 追加」は、字が在り、書き込みの最中でなく、書き込める間だけ押せる。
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

  // MARK: - 文言

  /// スレッドの頭の「行 N」（範囲なら「行 N〜M」。側をまたげば、差分の記号を付けて「行 −N〜+M」）。
  static func lineLabel(_ state: State) -> String {
    guard state.lines.start != nil else {
      return L10n.format(.editorPrThreadLine, state.language, state.lines.end.line)
    }
    let (start, end) = lineNumbers(state.lines)
    return L10n.format(.editorPrThreadLines, state.language, start, end)
  }

  /// 範囲の新しいコメントの欄の頭の「N〜M 行にコメント」（側をまたげば「−N〜+M 行にコメント」）。
  static func draftLabel(_ state: State) -> String {
    let (start, end) = lineNumbers(state.lines)
    return L10n.format(.editorPrDraftLines, state.language, start, end)
  }

  /// 範囲の両端の行の番号の文言（側をまたげば、差分の記号 − ＋ を付ける）。スレッドの頭・範囲の欄の頭・レビューの
  /// ポップアップの札が、この同じ規則で番号を出す。
  static func lineNumbers(_ lines: GitHubLineRange) -> (String, String) {
    let start = lines.start ?? lines.end
    guard start.side != lines.end.side else { return ("\(start.line)", "\(lines.end.line)") }
    let signed = { (line: GitHubLine) in (line.side == .old ? "−" : "+") + "\(line.line)" }
    return (signed(start), signed(lines.end))
  }

  /// アバターの頭文字（login の先頭 2 字。消えたアカウントは「?」）。
  static func initials(_ author: String?) -> String {
    guard let author, !author.isEmpty else { return "?" }
    return String(author.prefix(2))
  }

  /// 本文の先頭の、空でない 1 行（長ければ先頭だけ）。読む字は、最初の空白でない字までと、その行の上限の字（Unicode の
  /// スカラー）の数まで（畳んだスレッドの描き直しの仕事が本文の長さに依らない——結合記号を続けた 1 字でも組む字が増えない）。
  nonisolated static func firstLine(_ body: String) -> String {
    guard let text = body.firstIndex(where: { !$0.isWhitespace }) else { return "" }
    let start =
      body[..<text].lastIndex(where: \.isNewline).map(body.index(after:)) ?? body.startIndex
    let line = body[start...].prefix(summaryLimit).prefix { !$0.isNewline }
    return String(String.UnicodeScalarView(line.unicodeScalars.prefix(summaryLimit)))
  }

  /// 畳んだ頭に出す本文の先頭の、字（Unicode のスカラー）の数の上限（組む字を本文の長さに依らず抑える）。
  private nonisolated static let summaryLimit = 200

  /// `string` を幅 `width` に収めたもの（収まらなければ末尾を省く）。省いて 1 字も残らなければ nil。
  static func fitted(_ string: String, font: NSFont, width: CGFloat) -> String? {
    let cut = truncated(string, font: font, width: width)
    return cut.isEmpty || cut == ellipsis ? nil : cut
  }

  /// `string` が幅 `width` に収まらなければ、末尾を省いて「…」を付ける。残すのは、「…」を付けた幅が `width` に収まる、
  /// いちばん長い先頭（字の塊の境で切る）。1 字も残せなければ「…」だけ、「…」も収まらなければ空の文字列。返す文字列の
  /// 幅は `width` を超えない。収まるかは覚えた幅で確かめ、省いた結果は、字と字体と幅ごとに、最近使ったものを覚える
  /// ——同じ幅の描き直しでは字を組まない。極端に長い 1 行は、書記素の境を壊さず先頭の一定スカラー数で打ち切ってから
  /// 省略する（幅の測定へ無制限の文字列を渡さない）。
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

  /// 幅測定と省略へ渡す先頭の Unicode スカラー数の上限。
  private static let truncateScalarLimit = 1_024

  /// `string` が上限スカラー数を超えるときは、書記素の境を壊さず上限内に収まる先頭へ切り詰めて `(text, true)` を返す。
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

  /// 幅 `width` に収まらない `string` の、末尾を省いたもの（→ `truncated`）。`capped` のときは `string` の後ろに元の字が
  /// 残っていたため、`string` 全体＋「…」も候補に含める。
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
    // 合字やカーニングで 1〜数文字先の幅が局所的に狭くなる場合を吸収する。
    let slack = 4
    let upper = min(ends.count, best + 1 + slack)
    for next in (low + 1)..<upper where fits(ends[next]) { best = next }
    return String(string[..<ends[best]]) + ellipsis
  }

  /// 末尾を省いた結果の覚えの鍵——字の連なりと字体と幅と、事前打ち切りの有無。
  private struct CutKey: Hashable {
    let text: PrCommentStyle.TextKey
    let width: CGFloat
    let capped: Bool
  }

  private static var cuts = RecentMemo<CutKey, String>(limit: 256)

  private static let ellipsis = "…"
}
