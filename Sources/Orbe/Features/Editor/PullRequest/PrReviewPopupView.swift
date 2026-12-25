import AppKit
import SwiftUI

struct PrReviewPopupView: View {
  let popup: PrReviewPopup
  let state: PullRequestState
  @Environment(\.localization) private var l10n

  var body: some View {
    let tint = tint
    EditorPopupGround(tint: tint) {
      VStack(alignment: .leading, spacing: 0) {
        section(l10n.string(.editorPrReviewOverall)) {
          PrReviewMessageBox(popup: popup, state: state)
        }
        let pending = state.review?.pendingReview?.commentCount ?? 0
        if pending > 0 {
          section(l10n.format(.editorPrReviewPending, pending)) {
            PrPendingCommentList(
              popup: popup, comments: state.pendingComments, edited: state.editedComments)
          }
        }
        if state.outdatedThreadCount > 0 {
          PrPopupLink(
            text: l10n.format(.editorPrOutdatedThreads, state.outdatedThreadCount),
            action: popup.openOnGitHub
          )
          .padding(
            .horizontal, Theme.Layout.editorPrPopupPad + Theme.Layout.editorPrPopupHeadingPadX
          )
          .padding(.top, Theme.Layout.editorPrPopupSectionGap)
        }
        PrReviewFooter(popup: popup, state: state, tint: tint)
          .padding(.top, Theme.Layout.editorPrPopupPad)
        band
      }
    }
  }

  private var tint: Color? {
    guard state.reviewEvents.count > 1 else { return nil }
    switch state.reviewDraft.event {
    case .approve: return Color.theme.success
    case .requestChanges: return Color.theme.editorWaitingInk
    case .comment: return nil
    }
  }

  private func section<Content: View>(
    _ title: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: Theme.Layout.editorPrPopupSectionGap) {
      Text(title)
        .font(Font(Theme.Typography.editorPrPopupHeading))
        .foregroundStyle(Color.theme.editorMuted)
        .lineLimit(1)
        .padding(.horizontal, Theme.Layout.editorPrPopupHeadingPadX)
      content()
    }
    .padding([.top, .horizontal], Theme.Layout.editorPrPopupPad)
  }

  @ViewBuilder private var band: some View {
    if let block = state.submissionBlock {
      PrPopupBand(text: text(block), color: Color.theme.editorMuted)
    } else if let failure = state.submissionFailure {
      PrPopupBand(
        text: PrPanelText.writeFailure(failure, l10n.language), color: Color.theme.danger)
    }
  }

  private func text(_ block: PullRequestState.SubmissionBlock) -> String {
    switch block {
    case .loading: l10n.string(.editorPrReviewAwaitsLatest)
    case .stopped: l10n.string(.editorPrReviewStoppedAligning)
    case .noDiff: l10n.string(.editorPrReviewNoDiff)
    }
  }
}

private struct PrPopupBand: View {
  let text: String
  let color: Color

  var body: some View {
    Text(text)
      .font(Font.theme.editorDockCard)
      .lineSpacing(
        Theme.Typography.editorDockCard.extraLeading(
          lineHeight: Theme.Typography.editorDockCardLineHeight)
      )
      .foregroundStyle(color)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Theme.Layout.editorPrPopupBandPadX)
      .padding(.top, Theme.Layout.editorPrPopupBandPadTop)
      .padding(.bottom, Theme.Layout.editorPrPopupBandPadBottom)
      .background(color.opacity(Theme.Opacity.editorPrPopupBand))
      .overlay(alignment: .top) {
        Rectangle().fill(color.opacity(Theme.Opacity.editorPrPopupBandLine))
          .frame(height: Theme.Stroke.hairline)
      }
  }
}

private struct PrPopupLink: View {
  let text: String
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Text(text)
      .font(Font(Theme.Typography.editorPrPopupRow))
      .foregroundStyle(hovered ? Color.theme.editorText : Color.theme.editorMuted)
      .lineLimit(1)
      .contentShape(Rectangle())
      .onHover { hovered = $0 }
      .onTapGesture(perform: action)
  }
}

private struct PrPendingCommentList: View {
  let popup: PrReviewPopup
  let comments: [PullRequestState.PendingComment]
  let edited: Set<String>

  var body: some View {
    let rows = VStack(spacing: 0) {
      ForEach(comments, id: \.id) { comment in
        PrPendingCommentRow(comment: comment, isEdited: edited.contains(comment.id)) {
          popup.press(comment)
        }
      }
    }
    if comments.count > Theme.Layout.editorPrPopupRows {
      ScrollView(.vertical) { rows }
        .frame(
          height: Theme.Layout.editorPrPopupRow * CGFloat(Theme.Layout.editorPrPopupRows))
    } else {
      rows
    }
  }
}

private struct PrPendingCommentRow: View {
  let comment: PullRequestState.PendingComment
  let isEdited: Bool
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.localization) private var l10n
  @State private var hovered = false

  var body: some View {
    let placeable = comment.isPlaceable
    HStack(spacing: Theme.Layout.editorPrPopupRowGap) {
      Text(PrPanelText.place(comment.path, comment.lines))
        .font(Font(Theme.Typography.editorPrPopupRef))
        .foregroundStyle(placeable ? Color.theme.accentBright : Color.theme.editorMuted)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, Theme.Layout.editorPrPopupRefPadX)
        .background(
          RoundedRectangle(cornerRadius: Theme.Layout.editorPrPopupRefRadius)
            .fill(
              (placeable ? Color.theme.accentPrimary : Color.theme.surfaceInk)
                .opacity(Theme.Opacity.editorPrPopupRef))
        )
      Text(firstLine)
        .font(Font(Theme.Typography.editorPrPopupRow))
        .foregroundStyle(placeable ? Color.theme.textSecondary : Color.theme.editorMuted)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
      if isEdited { EditorTag(text: l10n.string(.editorPrReviewEditing)) }
    }
    .padding(.horizontal, Theme.Layout.editorPrPopupRowPadX)
    .frame(height: Theme.Layout.editorPrPopupRow)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorPrPopupRowRadius)
        .fill(hovered ? EditorInk(scheme).fill(Theme.Opacity.editorPrPopupField) : .clear)
    )
    .padding(
      .horizontal, -Theme.Layout.editorPrPopupRowPadX + Theme.Layout.editorPrPopupHeadingPadX
    )
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
    .onTapGesture(perform: action)
  }

  private var firstLine: String {
    comment.body.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
  }
}

private struct PrReviewFooter: View {
  let popup: PrReviewPopup
  let state: PullRequestState
  let tint: Color?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: Theme.Layout.editorPrPopupFooterGap) {
      Spacer(minLength: 0)
      if state.reviewEvents.count > 1 {
        HStack(spacing: Theme.Layout.editorPrPopupEventGap) {
          ForEach(state.reviewEvents, id: \.self) { event in
            PrReviewEventButton(
              event: event, isSelected: state.reviewDraft.event == event,
              isEnabled: state.canChoose(event)
            ) { state.chooseReviewEvent(event) }
          }
        }
      }
      EditorLargeButton(
        title: l10n.string(.editorPrReviewSubmit), key: .text("⌘↵"),
        ground: tint.map { .color($0) } ?? .accent, isEnabled: popup.canSubmit,
        action: { popup.submit() })
    }
    .padding(Theme.Layout.editorPrPopupPad)
    .overlay(alignment: .top) {
      Rectangle().fill(EditorInk(scheme).hairline(Theme.Opacity.editorPrPopupLine))
        .frame(height: Theme.Stroke.hairline)
    }
  }
}

private struct PrReviewEventButton: View {
  let event: GitHubReviewEvent
  let isSelected: Bool
  let isEnabled: Bool
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.localization) private var l10n

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.editorPrPopupEventRadius)
    HStack(spacing: Theme.Layout.editorPrPopupEventGap) {
      EditorGlyphView(
        glyph: glyph, size: Theme.Layout.editorPrPopupEventGlyph,
        color: isSelected ? (hue ?? Color.theme.textPrimary) : Color.theme.editorMuted)
      Text(l10n.string(label))
        .font(
          Font(
            isSelected
              ? Theme.Typography.editorPrPopupEventSelected : Theme.Typography.editorPrPopupEvent)
        )
        .foregroundStyle(isSelected ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
        .fixedSize()
    }
    .padding(.leading, Theme.Layout.editorPrPopupEventPadLeading)
    .padding(.trailing, Theme.Layout.editorPrPopupEventPadTrailing)
    .frame(height: Theme.Layout.editorPrPopupEvent)
    .background(shape.fill(isSelected ? ground : .clear))
    .overlay(shape.strokeBorder(isSelected ? border : line, lineWidth: Theme.Stroke.hairline))
    .opacity(isEnabled ? 1 : Theme.Opacity.disabled)
    .contentShape(Rectangle())
    .onTapGesture { if isEnabled { action() } }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(l10n.string(label))
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
  }

  private var line: Color { EditorInk(scheme).hairline(Theme.Opacity.editorPrPopupLine) }

  private var hue: Color? {
    switch event {
    case .approve: Color.theme.success
    case .requestChanges: Color.theme.editorWaiting
    case .comment: nil
    }
  }

  private var ground: Color {
    switch event {
    case .approve: Color.theme.success.opacity(Theme.Opacity.editorPrPopupApproveOn)
    case .requestChanges: Color.theme.editorWaitingInk.opacity(Theme.Opacity.editorPrPopupChangesOn)
    case .comment: Color.theme.surfaceInk.opacity(Theme.Opacity.editorPrPopupEventOn)
    }
  }

  private var border: Color {
    switch event {
    case .approve: Color.theme.success.opacity(Theme.Opacity.editorPrPopupApproveOnBorder)
    case .requestChanges:
      Color.theme.editorWaitingInk.opacity(Theme.Opacity.editorPrPopupChangesOnBorder)
    case .comment: Color.theme.surfaceInk.opacity(Theme.Opacity.editorPrPopupEventOnBorder)
    }
  }

  private var glyph: EditorGlyphs.Glyph {
    switch event {
    case .approve: EditorGlyphs.check
    case .requestChanges: EditorGlyphs.requestChanges
    case .comment: EditorGlyphs.comment
    }
  }

  private var label: L10nKey {
    switch event {
    case .approve: .editorPrReviewApprove
    case .requestChanges: .editorPrReviewRequestChanges
    case .comment: .editorPrReviewComment
    }
  }
}
