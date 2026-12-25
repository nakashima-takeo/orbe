import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

enum PrOverviewControl: Hashable {
  case description
  case checks
  case log(URL)
  case checkLog(Int, URL)
  case moreChecks
  case place(String)
  case show(String)
}

struct PrOverviewValue: Equatable {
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
    let drift: BranchPullRequest.Drift?
    let descriptionOpen: Bool?
  }

  struct Status: Equatable {
    let results: GitHubPullRequestResults?
    let failed: Bool
    let checksOpen: Bool
  }

  struct Threads: Equatable {
    let unresolved: [PullRequestState.UnresolvedThread]
    let resolved: Int
    let now: Date
  }

  let head: Head
  let status: Status
  let threads: Threads?
  let language: Language
}

@MainActor
enum PrOverviewPicture {
  struct Section {
    let layer: ZoneLayer
    let height: CGFloat
  }

  static let descriptionID = "description"

  static func contentWidth(_ width: CGFloat) -> CGFloat {
    max(
      1,
      min(width, Size.editorPrOverviewMaxWidth) - Size.editorPrOverviewLeading
        - Size.editorPrOverviewTrailing)
  }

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
