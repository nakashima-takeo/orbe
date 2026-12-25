import SwiftUI

extension EditorBarRoot {
  @ViewBuilder var pullRequestMiddle: some View {
    let panel = pullRequestPanel
    if let content = panel.state?.content {
      HStack(spacing: Self.spacing) {
        EditorBarSeparator()
        PrBarChip(content: content)
          .onBarChipFrameChange { shell.barChipFrameDidChange(.pullRequest, $0) }
      }
      .editorBarPart(drops: .chip, grows: .chipWide)
      refreshButton
      EditorBarIconButton(
        glyph: EditorGlyphs.openFile, help: localization.string(.editorPrOpenOnGitHub),
        action: panel.openOnGitHub)
    } else {
      HStack(spacing: Self.spacing) {
        EditorBarSeparator()
        refreshButton
      }
    }
  }

  @ViewBuilder var pullRequestTrailing: some View {
    let review = reviewPopup
    if review.isAvailable {
      let count = review.state?.review?.pendingReview?.commentCount ?? 0
      EditorBarActionButton(
        title: localization.string(.editorPrReview), isOpen: review.isOpen,
        isEnabled: review.canOpen, help: reviewHelp(count: count),
        accessibilityName: reviewName(count: count), action: review.toggle,
        badge: { if count > 0 { PrBarPendingCount(count: count) } })
    }
  }

  private func reviewHelp(count: Int) -> String {
    if !reviewPopup.canOpen, let failure = reviewPopup.state?.reviewFailure {
      return PrPanelText.reviewReadFailure(failure, localization)
    }
    return reviewName(count: count)
  }

  private func reviewName(count: Int) -> String {
    guard count > 0 else { return localization.string(.editorPrReview) }
    return localization.format(.editorPrReviewButtonPending, count)
  }

  private var refreshButton: some View {
    EditorBarIconButton(
      glyph: EditorGlyphs.refresh, help: localization.string(.editorPrRefresh),
      action: pullRequestPanel.refresh)
  }
}

struct PrBarChip: View {
  let content: GitHubPullRequestContent
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorBarChip(
      help: l10n.format(
        .editorPrBarChip, content.number, content.headRefName, content.baseRefName),
      content: {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Theme.Layout.editorBarChipGap) {
            number
            Text(content.headRefName).fixedSize()
            EditorGlyphView(
              glyph: EditorGlyphs.arrowRight, size: Theme.Layout.editorPrBarGlyph,
              color: Color.theme.editorMuted)
            Text(content.baseRefName).foregroundStyle(Color.theme.editorMuted).fixedSize()
          }
          HStack(spacing: Theme.Layout.editorBarChipGap) {
            number
            Text(content.headRefName).fixedSize()
          }
          HStack(spacing: Theme.Layout.editorBarChipGap) {
            number
            EditorReadableName(
              content.headRefName, prefixLength: Theme.Layout.editorBarChipReadablePrefix,
              truncation: .tail
            ) { Text($0) }
          }
        }
      })
  }

  private var number: some View {
    Text("#\(content.number)").foregroundStyle(Color.theme.editorMuted).fixedSize()
  }
}

struct PrBarPendingCount: View {
  let count: Int

  var body: some View {
    HStack(spacing: Theme.Layout.editorPrBarCountGap) {
      EditorGlyphView(
        glyph: EditorGlyphs.comment, size: Theme.Layout.editorPrBarGlyph,
        color: Color.theme.editorWaiting)
      Text("\(count)").font(Font.theme.editorBarCount).foregroundStyle(Color.theme.editorWaiting)
    }
  }
}
