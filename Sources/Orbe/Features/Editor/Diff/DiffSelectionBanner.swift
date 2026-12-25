import AppKit
import Observation
import SwiftUI

@Observable
@MainActor
final class DiffSelectionBannerState {
  var bucket: DiffStageBucket = .unstaged
  var count = 0
}

struct DiffSelectionBanner: View {
  let state: DiffSelectionBannerState
  let localization: LocalizationStore
  let fontResolver: ChromeFontResolver
  let onAction: (DiffStageAction.Operation) -> Void
  let onClear: () -> Void

  var body: some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .background(Color.theme.editorDiffSelectionBannerGround)
      .overlay(alignment: .bottom) {
        Rectangle()
          .fill(Color.theme.editorDiffSelectionBannerLine)
          .frame(height: Theme.Stroke.hairline)
      }
      .environment(\.localization, localization)
      .environment(\.chromeFontResolver, fontResolver)
  }

  var content: some View {
    ViewThatFits(in: .horizontal) {
      bannerRow(showsSummary: true, truncatesPrimary: false)
      bannerRow(showsSummary: false, truncatesPrimary: false)
      bannerRow(showsSummary: false, truncatesPrimary: true)
    }
    .padding(.horizontal, Theme.Layout.editorDiffSelectionBannerPadX)
  }

  @ViewBuilder
  private func bannerRow(showsSummary: Bool, truncatesPrimary: Bool) -> some View {
    HStack(spacing: Theme.Layout.editorDiffSelectionBannerGap) {
      if showsSummary {
        Text(summaryTitle)
          .font(Font.theme.editorDiffSelectionBanner)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .fixedSize()
      }
      DiffSelectionPrimaryButton(title: primaryTitle, truncates: truncatesPrimary) {
        onAction(state.bucket == .staged ? .unstage : .stage)
      }
      if state.bucket == .unstaged {
        EditorTextButton(
          title: localization.string(.editorScmBandDiscard), style: .plain
        ) {
          onAction(.discard)
        }
        .layoutPriority(1)
      }
      EditorTextButton(
        title: localization.string(.editorDiffClearSelection), style: .plain, action: onClear
      )
      .layoutPriority(1)
    }
  }

  private var summaryTitle: String {
    let key: L10nKey =
      state.count == 1 ? .editorDiffSelectionBannerOne : .editorDiffSelectionBannerOther
    return localization.format(key, state.count)
  }

  private var primaryTitle: String {
    let key: L10nKey =
      switch (state.bucket, state.count == 1) {
      case (.unstaged, true): .editorDiffStageSelectedOne
      case (.unstaged, false): .editorDiffStageSelectedOther
      case (.staged, true): .editorDiffUnstageSelectedOne
      case (.staged, false): .editorDiffUnstageSelectedOther
      }
    return localization.format(key, state.count)
  }
}

private struct DiffSelectionPrimaryButton: View {
  let title: String
  let truncates: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Text(title)
      .font(Font.theme.editorDiffSelectionBannerPrimary)
      .foregroundStyle(Color.theme.onAccent)
      .lineLimit(1)
      .truncationMode(.tail)
      .fixedSize(horizontal: !truncates, vertical: true)
      .padding(.horizontal, Theme.Layout.editorTextButtonPadX)
      .frame(height: Theme.Layout.editorTextButton)
      .background(
        RoundedRectangle(cornerRadius: Theme.Layout.editorTextButtonRadius)
          .fill(hovering ? Color.theme.accentBright : Color.theme.accentPrimary)
      )
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
      .onTapGesture(perform: action)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(title)
      .accessibilityAddTraits(.isButton)
  }
}

final class DiffSelectionBannerHost: NSHostingView<DiffSelectionBanner> {
  override var acceptsFirstResponder: Bool { false }
}
