import AppKit
import OrbeEditorCore

/// スレッドと新しいコメントの欄の絵を組む（中身・状態・幅 → 絵の純関数）。
///
/// 箱は本文の区画の左端から始まり、右に 16、上に 4、下に 8 の空きを持つ（角丸 6・枠 1・影 0 10 30）。開いたスレッドは、頭（高さ
/// 26 と下縁 1。上の 2 角だけ丸い。「行 N」（範囲なら「行 N〜M」）・状態・「解決」・「折りたたむ」）・コメントの列（アバターの
/// 頭文字の円・書いた人と時刻と未送信の札・自分のコメントの「編集」「削除」・本文。編集しているコメントは、本文の代わりに
/// 編集の欄）・返信の行（返信欄・「レビューに追加」・「解決して返信」）・失敗の文。畳んだ
/// スレッドは頭の帯だけ（4 角とも丸い）で、「行 N」の後に最初のコメントの書いた人と本文の先頭 1 行を出す。新しいコメントの欄は、
/// 箱から頭とコメントの列を除いた形（返信欄・「レビューに追加」・「キャンセル」）で、範囲の欄だけ、箱の中の最初の行（高さ 26）に
/// 「N〜M 行にコメント」を出す。書き込めない間（欄の行を移している・行が現在の diff に無い）は「レビューに追加」を押せない
/// 姿にする。置き場所の文（→ `PrCommentNotice`）は失敗の文の上に出す。自分の未送信のコメント 1 つだけのスレッドの畳んだ
/// 姿は、1 行の札と、編集している間のカード（→ `PrCommentPicture+Banner`）。
@MainActor
enum PrCommentPicture {
  /// 中身の外の状態（付いた行の範囲・ホバー・書き込みの最中・失敗の文・置き場所の文・書き込めるか・畳めるか・文言の言語）。
  /// 入力欄ごとの状態（主か・字があるか）は、欄の部品（`PrCommentComposer`）から読む。
  struct State {
    let lines: GitHubLineRange
    let hovered: PrCommentControl?
    let isWriting: Bool
    let failure: String?
    let notice: PrCommentNotice?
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

  /// 組んだ絵と、その絵のリンクの行き先（コメントの id → 本文の層の中の通し番号 → URL）と、開いたスレッドのコメントごとの
  /// 縦の範囲（コメントの id → 絵の座標の上端〜下端）。
  struct Composed {
    let picture: ZonePicture
    let links: [String: [Int: URL]]
    var comments: [String: Range<CGFloat>] = [:]
  }

  /// 頭の帯の敷き方。
  enum Head {
    /// 箱の上端に高さ 26 の帯と下縁 1（上の 2 角だけ丸い）。
    case top
    /// 箱の中の全体が帯（4 角とも丸い・下縁なし）。
    case whole
  }

  /// 箱の形——外の空き（上・右・下。左は本文の区画の左端）・角丸・地・枠・影。
  struct Shell {
    let top: CGFloat
    let right: CGFloat
    let bottom: CGFloat
    let radius: CGFloat
    let fill: NSColor
    var stroke: ZoneBox.Stroke?
    var shadow: ZoneBox.Shadow?

    /// スレッドと新しいコメントの欄の箱。
    static let thread = Shell(
      top: Size.editorPrThreadTop, right: Size.editorPrThreadRight,
      bottom: Size.editorPrThreadBottom, radius: Size.editorPrThreadRadius,
      fill: Theme.Color.editorPrThreadGround,
      stroke: .init(color: Theme.Color.editorPrThreadBorder, width: 1),
      shadow: .init(
        color: Theme.Color.editorPrThreadShadow, offset: Size.editorPrThreadShadowY,
        blur: Size.editorPrThreadShadowBlur))
  }

  private typealias Size = Theme.Layout

  /// 箱の最小の幅。
  private static let minimumWidth: CGFloat = 240

  /// 幅 `width`（本文の区画の幅）の、形 `shell` の箱の矩形（高さは 0）。
  static func box(_ width: CGFloat, _ shell: Shell = .thread) -> CGRect {
    CGRect(x: 0, y: shell.top, width: max(minimumWidth, width - shell.right), height: 0)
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

  // MARK: - 開いたスレッド

  static func expanded(
    _ thread: GitHubPullRequestReview.Thread, entries: [Entry], composer: PrCommentComposer,
    _ state: State, width: CGFloat
  ) -> Composed {
    var canvas = PrCommentCanvas(state: state)
    let frame = box(width)
    var y = frame.minY + 1
    header(thread, collapsed: false, in: frame, top: y, &canvas)
    y += Size.editorPrThreadHead + 1 + Size.editorPrThreadListPadY
    var spans: [String: Range<CGFloat>] = [:]
    for (index, entry) in entries.enumerated() {
      if index > 0 { y += Size.editorPrThreadCommentGap }
      let top = y
      y += comment(entry, in: frame, top: y, &canvas)
      spans[entry.comment.id] = top..<y
    }
    y += Size.editorPrThreadListPadY
    if thread.canReply {
      let resolves = !thread.isResolved && thread.canResolve
      y += reply(
        composer, buttons: resolves ? [.add, .resolveReply] : [.add], in: frame, top: y, &canvas)
      y += Size.editorPrThreadListPadY
    }
    y += notice(in: frame, top: y, &canvas)
    y += failure(in: frame, top: y, &canvas)
    var composed = canvas.finish(frame, bottom: y + 1, head: .top)
    composed.comments = spans
    return composed
  }

  // MARK: - 畳んだスレッド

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
      canvas.label(
        truncated(summary, font: font, width: right - Size.editorPrThreadGap - left), font: font,
        color: Theme.Color.textMuted, x: left,
        baseline: PrCommentStyle.baseline(top: top, height: Size.editorPrThreadHead, font: font))
    }
    return canvas.finish(frame, bottom: top + Size.editorPrThreadHead + 1, head: .whole)
  }

  // MARK: - 新しいコメントの欄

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
      y += Size.editorPrThreadHead
    } else {
      y += Size.editorPrThreadListPadY
    }
    y += reply(composer, buttons: [.add, .cancel], in: frame, top: y, &canvas)
    y += Size.editorPrThreadListPadY
    y += notice(in: frame, top: y, &canvas)
    y += failure(in: frame, top: y, &canvas)
    return canvas.finish(frame, bottom: y + 1, head: nil)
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
  static func firstLine(_ body: String) -> String {
    guard let text = body.firstIndex(where: { !$0.isWhitespace }) else { return "" }
    let start =
      body[..<text].lastIndex(where: \.isNewline).map(body.index(after:)) ?? body.startIndex
    let line = body[start...].prefix(summaryLimit).prefix { !$0.isNewline }
    return String(String.UnicodeScalarView(line.unicodeScalars.prefix(summaryLimit)))
  }

  /// 畳んだ頭に出す本文の先頭の、字（Unicode のスカラー）の数の上限（組む字を本文の長さに依らず抑える）。
  private static let summaryLimit = 200

  /// `string` を幅 `width` に収めたもの（収まらなければ末尾を省く）。省いて 1 字も残らなければ nil。
  static func fitted(_ string: String, font: NSFont, width: CGFloat) -> String? {
    let cut = truncated(string, font: font, width: width)
    return cut.isEmpty || cut == ellipsis ? nil : cut
  }

  /// `string` が幅 `width` に収まらなければ、末尾を省いて「…」を付ける。残すのは、「…」を付けた幅が `width` に収まる、
  /// いちばん長い先頭（字の塊の境で切る）。1 字も残せなければ「…」だけ、「…」も収まらなければ空の文字列。返す文字列の
  /// 幅は `width` を超えない。収まるかは覚えた幅で確かめ、省いた結果は、字と字体と幅ごとに、最近使ったものを覚える
  /// ——同じ幅の描き直しでは字を組まない。
  static func truncated(_ string: String, font: NSFont, width: CGFloat) -> String {
    guard width > 0 else { return "" }
    guard PrCommentStyle.width(string, font) > width else { return string }
    return cuts.value(for: CutKey(text: PrCommentStyle.TextKey(string, font), width: width)) {
      cut(string, font: font, width: width)
    }
  }

  /// 幅 `width` に収まらない `string` の、末尾を省いたもの（→ `truncated`）。
  private static func cut(_ string: String, font: NSFont, width: CGFloat) -> String {
    let fits = { (end: String.Index) in
      PrCommentStyle.width(String(string[..<end]) + ellipsis, font) <= width
    }
    // 切る所の見当は、幅から「…」の幅を引いた位置にいちばん近い字の境目に付け、そこから実際の幅で前後へ合わせる（見当が
    // ずれるのは、境目への丸めと、「…」との間の詰めがあるため）。
    let ends = Array(string.indices)
    let guess = string.utf16.index(
      string.utf16.startIndex,
      offsetBy: PrCommentStyle.line(string, font).offset(
        atX: max(0, width - PrCommentStyle.width(ellipsis, font))))
    var cut = ends.lastIndex { $0 <= guess } ?? 0
    while cut > 0, !fits(ends[cut]) { cut -= 1 }
    while cut + 1 < ends.count, fits(ends[cut + 1]) { cut += 1 }
    guard cut > 0 || fits(ends[0]) else { return "" }
    return String(string[..<ends[cut]]) + ellipsis
  }

  /// 末尾を省いた結果の覚えの鍵——字の連なりと字体と幅。
  private struct CutKey: Hashable {
    let text: PrCommentStyle.TextKey
    let width: CGFloat
  }

  private static var cuts = RecentMemo<CutKey, String>(limit: 256)

  private static let ellipsis = "…"
}
