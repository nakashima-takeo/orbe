import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// 概要の押せる場所（説明の中のリンクは、コメントの本文と同じ `PrCommentControl.link`）。
enum PrOverviewControl: Hashable {
  /// 「説明を表示」「説明を隠す」。
  case description
  /// 「すべて表示」「折りたたむ」。
  case checks
  /// チェックの行の「ログを表示」（最初の失敗したチェック）と、開いたチェックの一覧の行の「ログを表示」（一覧の中の番号つき）。
  case log(URL)
  case checkLog(Int, URL)
  /// チェックの一覧の「ほか N 件」。
  case moreChecks
  /// 未解決のスレッドの行の場所（ファイルのパスと行番号）と「表示」（id はスレッドの id）。
  case place(String)
  case show(String)
}

/// 概要の値——絵に組むものの全部。PR の状態と PR のパネルから導く（→ `PrOverviewZone`）。
struct PrOverviewValue: Equatable {
  /// 頭の行・題・ブランチの行。
  struct Head: Equatable {
    let number: Int
    let title: String
    let author: String?
    let commitCount: Int
    let additions: Int
    let deletions: Int
    let isDraft: Bool
    let headRef: String
    let baseRef: String
    /// 手元とのずれ（数え終わっていなければ nil）。
    let drift: BranchPullRequest.Drift?
    /// 説明の開閉（説明が空なら nil で、「説明を表示」を出さない）。
    let descriptionOpen: Bool?
  }

  /// 「状態」——結果（まだ読めていなければ nil）・一度も読めずに失敗したか・チェックの一覧の開閉。
  struct Status: Equatable {
    let results: GitHubPullRequestResults?
    let failed: Bool
    let checksOpen: Bool
  }

  /// 未解決のスレッド——未解決のスレッドの列と解決済みの数と、相対の時刻を出す今の時刻（1 分ごとに進む）。
  struct Threads: Equatable {
    let unresolved: [PullRequestState.UnresolvedThread]
    let resolved: Int
    let now: Date
  }

  let head: Head
  let status: Status
  /// レビューのやりとりがまだ読めていなければ nil（区分を出さない）。
  let threads: Threads?
  let language: Language
}

/// 概要の絵を組む純関数（値・ホバー・幅 → 絵）。デザインの見本の `.ov`——余白は上 20・右 24・下 16・左 22、最大幅 940・左寄せで、上から
/// 頭の行・題・ブランチの行（→ この型）、説明（コメントの本文と同じ組み方 → `PrCommentBody`）、「状態」（→ `+Status`）、
/// 未解決のスレッド（→ `+Threads`）。区分ごとに別の層にし、層の中の座標は区分の左上から。1 行に収まらない行は、行の右端
/// （ページの右の余白の手前）で切る——収まらない字は末尾を「…」に置き換え、入らない部品は置かない。
@MainActor
enum PrOverviewPicture {
  /// 区分 1 つ——層と高さ。
  struct Section {
    let layer: ZoneLayer
    let height: CGFloat
  }

  /// 説明の id（`PrCommentBodies` に渡すコメントの id と、リンクの押せる場所の id）。
  static let descriptionID = "description"

  /// 本体の幅 `width` での、区分の幅（最大幅 940 から左右の余白を除く）。
  static func contentWidth(_ width: CGFloat) -> CGFloat {
    max(
      1,
      min(width, Size.editorPrOverviewMaxWidth) - Size.editorPrOverviewLeading
        - Size.editorPrOverviewTrailing)
  }

  /// 区分を上から積んだ絵。`description` は説明の本文の層と高さ（開いていて組み終えていれば）。区分の間の空きは、説明の上が 12。
  /// 「状態」と未解決のスレッドは、区分の見出しが上の空きを持つ。
  static func compose(
    head: Section, description: Section?, status: Section, threads: Section?
  ) -> ZonePicture {
    let left = Size.editorPrOverviewLeading
    var y = Size.editorPrOverviewTop
    var layers: [(origin: CGPoint, layer: ZoneLayer)] = [(CGPoint(x: left, y: y), head.layer)]
    y += head.height
    if let description {
      y += Size.editorPrOverviewDescriptionTop
      layers.append((CGPoint(x: left, y: y), description.layer))
      y += description.height
    }
    layers.append((CGPoint(x: left, y: y), status.layer))
    y += status.height
    if let threads {
      layers.append((CGPoint(x: left, y: y), threads.layer))
      y += threads.height
    }
    return ZonePicture(height: y + Size.editorPrOverviewBottom, layers: layers)
  }

  /// 頭の行（`.ovm`。高さ 20）・題（上 8。sans 24 semibold・行高 1.25・選べる文）・ブランチの行（上 10。高さ 22）。区分の幅は
  /// `width`。
  static func head(
    _ head: PrOverviewValue.Head, hovered: PrOverviewControl?, width: CGFloat, language: Language
  ) -> Section {
    let l10n = LocalizationStore(language: language)
    var meta = Strip(top: 0, height: Size.editorPrPill, right: width)
    self.meta(head, into: &meta, l10n)
    let titleTop = Size.editorPrPill + Size.editorPrOverviewTitleTop
    let titleFont = Fonts.editorPrOverviewTitle
    let lineHeight = (titleFont.pointSize * Fonts.editorPrOverviewTitleLineHeight).rounded()
    let typeset = ZoneTextLayout.typeset(
      ZoneStyledText([
        (
          head.title,
          ZoneTextStyle(
            font: titleFont, color: Ink.textPrimary, kern: Fonts.editorPrOverviewTitleTracking)
        )
      ]),
      width: width)
    let lines = max(1, typeset.lines.count)
    let title = ZoneText(
      id: "title", typeset: typeset,
      origins: (0..<typeset.lines.count).map {
        CGPoint(
          x: 0,
          y: PrCommentStyle.baseline(
            top: titleTop + CGFloat($0) * lineHeight, height: lineHeight, font: titleFont))
      })
    let branchTop = titleTop + CGFloat(lines) * lineHeight + Size.editorPrOverviewBranchTop
    var branch = Branches(head: head, hovered: hovered, width: width, l10n: l10n)
    let bottom = branch.place(top: branchTop)
    return Section(
      layer: ZoneLayer(elements: meta.elements + branch.elements, texts: [title]), height: bottom)
  }

  /// 頭の行の部品（間 8・mono 11.5・muted）: 状態の札・`#番号`・作者（頭文字の丸と名前）・「コミット N」・追加と削除の行数。
  /// 区切りは `·`。
  private static func meta(
    _ head: PrOverviewValue.Head, into strip: inout Strip, _ l10n: LocalizationStore
  ) {
    let font = Fonts.editorPrOverviewMeta
    let gap = Size.editorPrOverviewMetaGap
    strip.pill(isDraft: head.isDraft, l10n)
    strip.gap(gap)
    strip.text("#\(head.number)", font, Ink.editorMuted)
    if let author = head.author {
      strip.gap(gap)
      strip.text("·", font, Ink.editorMuted)
      strip.gap(gap)
      strip.avatar(author)
      strip.gap(Size.editorPrOverviewAvatarGap)
      strip.text(author, font, Ink.textSecondary)
    }
    strip.gap(gap)
    strip.text("·", font, Ink.editorMuted)
    strip.gap(gap)
    strip.text(l10n.format(.editorPrCommitTotal, head.commitCount), font, Ink.editorMuted)
    strip.gap(gap)
    strip.text("·", font, Ink.editorMuted)
    strip.gap(gap)
    let lines = Fonts.editorPrOverviewLines
    strip.text("+\(head.additions.formatted())", lines, Ink.diffAdded)
    strip.gap(Size.editorPrOverviewLinesGap)
    strip.text("−\(head.deletions.formatted())", lines, Ink.diffRemoved)
  }
}
