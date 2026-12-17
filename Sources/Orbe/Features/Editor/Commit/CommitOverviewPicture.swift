import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// コミット概要の押せる部品。
enum CommitOverviewControl: Hashable {
  case reload
}

/// コミット概要の描画値（`CommitOverviewZone` が `CommitSummary`・`CommitDetailStore`・`isUnpushed` から導く）。
struct CommitOverviewValue: Equatable {
  struct Stats: Equatable {
    let fileCount: Int
    let added: Int
    let deleted: Int
  }

  enum State: Equatable {
    case loading
    case ready
    case empty
    case failed(GitCommitDetailFailure)
  }

  struct Head: Equatable {
    let shortSha: String
    let subject: String
    let author: String?
    let authoredAgo: String?
    let isUnpushed: Bool
    let stats: Stats?
  }

  struct Footer: Equatable {
    let firstParentShortSha: String?
    let state: State
  }

  let shortSha: String
  let subject: String
  let body: String
  let author: String?
  let authoredAgo: String?
  let isUnpushed: Bool
  let firstParentShortSha: String?
  let stats: Stats?
  let state: State
  let language: Language

  var head: Head {
    Head(
      shortSha: shortSha, subject: subject, author: author, authoredAgo: authoredAgo,
      isUnpushed: isUnpushed, stats: stats)
  }

  var footer: Footer? {
    guard firstParentShortSha != nil || state != .ready else { return nil }
    return Footer(firstParentShortSha: firstParentShortSha, state: state)
  }
}

/// コミット概要・本文・マージ注記・状態カードの絵を独立した層として組む純関数。
@MainActor
enum CommitOverviewPicture {
  /// 区分 1 つ——層と高さ。
  struct Section {
    let layer: ZoneLayer
    let height: CGFloat
  }

  static func contentWidth(_ width: CGFloat) -> CGFloat {
    max(
      1,
      min(width, Size.editorCommitOverviewMaxWidth) - Size.editorCommitOverviewLeading
        - Size.editorCommitOverviewTrailing)
  }

  static func head(_ head: CommitOverviewValue.Head, width: CGFloat, language: Language) -> Section
  {
    var composer = HeadComposer(
      head: head, width: width, l10n: LocalizationStore(language: language))
    return composer.build()
  }

  static func compose(head: Section, body: Section?, footer: Section?) -> ZonePicture {
    let left = Size.editorCommitOverviewLeading
    var y = Size.editorCommitOverviewTop
    var layers: [(origin: CGPoint, layer: ZoneLayer)] = [(CGPoint(x: left, y: y), head.layer)]
    y += head.height
    if let body {
      y += Size.editorCommitOverviewBodyTop
      layers.append((CGPoint(x: left, y: y), body.layer))
      y += body.height
    }
    if let footer {
      layers.append((CGPoint(x: left, y: y), footer.layer))
      y += footer.height
    }
    return ZonePicture(height: y + Size.editorCommitOverviewBottom, layers: layers)
  }

  /// 値から全 3 層を同期に組み立てる（主に単体テスト・純関数検証用）。
  static func render(
    _ value: CommitOverviewValue, hovered: CommitOverviewControl?, width: CGFloat
  ) -> ZonePicture {
    let cw = contentWidth(width)
    let headSection = head(value.head, width: cw, language: value.language)
    let bodySection: Section? =
      if value.body.isEmpty {
        nil
      } else {
        {
          let built = CommitOverviewBody.make(value.body, width: cw)
          return Section(layer: built.layer, height: built.height)
        }()
      }
    let footerSection = value.footer.map {
      footer($0, hovered: hovered, width: cw, language: value.language)
    }
    return compose(head: headSection, body: bodySection, footer: footerSection)
  }

  static func failureMessage(_ failure: GitCommitDetailFailure, l10n: LocalizationStore) -> String {
    switch failure {
    case .commitMissing: l10n.string(.editorCommitFailureMissing)
    case .shallowParentMissing: l10n.string(.editorCommitFailureShallowParent)
    case .parentMissing: l10n.string(.editorCommitFailureParentMissing)
    case .failed: l10n.string(.editorCommitFailureRead)
    }
  }
}

@MainActor
private struct HeadComposer {
  let head: CommitOverviewValue.Head
  let width: CGFloat
  let l10n: LocalizationStore
  var elements: [ZoneElement] = []
  var texts: [ZoneText] = []
  var y: CGFloat = 0

  mutating func build() -> CommitOverviewPicture.Section {
    placeMeta()
    y = Size.editorCommitOverviewMetaHeight + Size.editorCommitOverviewTitleTop
    placeTitle()
    return CommitOverviewPicture.Section(
      layer: ZoneLayer(elements: elements, texts: texts), height: y)
  }

  private mutating func placeMeta() {
    let font = Fonts.editorCommitOverviewMeta
    let gap = Size.editorCommitOverviewMetaGap
    var strip = Strip(top: 0, height: Size.editorCommitOverviewMetaHeight, right: width)
    strip.text(l10n.string(.editorCommitLabel), font, Ink.editorMuted)
    strip.gap(gap)
    placeShaPill(into: &strip, font: font)

    if let author = head.author {
      appendSeparator(&strip, font: font, gap: gap)
      strip.avatar(
        author, side: Size.editorCommitOverviewAvatar, font: Fonts.editorCommitOverviewAvatar)
      strip.gap(Size.editorCommitOverviewAvatarGap)
      strip.text(author, font, Ink.textSecondary)
    }
    if let authoredAgo = head.authoredAgo {
      appendSeparator(&strip, font: font, gap: gap)
      strip.text(authoredAgo, font, Ink.editorMuted)
    }
    if head.isUnpushed {
      appendSeparator(&strip, font: font, gap: gap)
      strip.text(l10n.string(.editorCommitUnpushed), font, Ink.accentBright)
    }
    if let stats = head.stats {
      appendSeparator(&strip, font: font, gap: gap)
      let files = l10n.plural(
        stats.fileCount, one: .editorCommitChangedFilesOne, other: .editorCommitChangedFilesOther)
      strip.text(files, font, Ink.editorMuted)
      if stats.added > 0 || stats.deleted > 0 {
        appendSeparator(&strip, font: font, gap: gap)
        let linesFont = Fonts.editorCommitOverviewLines
        if stats.added > 0 { strip.text("+\(stats.added.formatted())", linesFont, Ink.diffAdded) }
        if stats.added > 0 && stats.deleted > 0 { strip.gap(Size.editorCommitOverviewLinesGap) }
        if stats.deleted > 0 {
          strip.text("−\(stats.deleted.formatted())", linesFont, Ink.diffRemoved)
        }
      }
    }
    elements += strip.elements
  }

  private func appendSeparator(_ strip: inout Strip, font: NSFont, gap: CGFloat) {
    strip.gap(gap)
    strip.text("·", font, Ink.editorMuted)
    strip.gap(gap)
  }

  private mutating func placeShaPill(into strip: inout Strip, font: NSFont) {
    let typeset = ZoneTextLayout.typeset(
      ZoneStyledText([(head.shortSha, ZoneTextStyle(font: font, color: Ink.textPrimary))]),
      width: .greatestFiniteMagnitude)
    let textWidth = typeset.lines.first?.width ?? PrCommentStyle.width(head.shortSha, font)
    let padX = Size.editorCommitOverviewShaPadX
    let pillWidth = padX * 2 + ceil(textWidth)
    guard let left = strip.take(pillWidth) else { return }
    strip.elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: left, y: 0, width: pillWidth, height: strip.height),
          radius: .init(Size.editorCommitOverviewShaRadius),
          fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorCommitOverviewShaGround))))
    if !typeset.lines.isEmpty {
      let baseline = PrCommentStyle.baseline(top: 0, height: strip.height, font: font)
      texts.append(
        ZoneText(
          id: "sha", typeset: typeset,
          origins: typeset.lines.indices.map { _ in CGPoint(x: left + padX, y: baseline) }))
    }
  }

  private mutating func placeTitle() {
    let font = Fonts.editorCommitOverviewTitle
    let lineHeight = (font.pointSize * Fonts.editorCommitOverviewTitleLineHeight).rounded()
    let typeset = ZoneTextLayout.typeset(
      ZoneStyledText([
        (
          head.subject,
          ZoneTextStyle(
            font: font, color: Ink.textPrimary, kern: Fonts.editorCommitOverviewTitleTracking)
        )
      ]),
      width: width)
    if !typeset.lines.isEmpty {
      let startY = y
      texts.append(
        ZoneText(
          id: "title", typeset: typeset,
          origins: typeset.lines.indices.map {
            CGPoint(
              x: 0,
              y: PrCommentStyle.baseline(
                top: startY + CGFloat($0) * lineHeight, height: lineHeight, font: font))
          }))
    }
    y += CGFloat(max(1, typeset.lines.count)) * lineHeight
  }
}
