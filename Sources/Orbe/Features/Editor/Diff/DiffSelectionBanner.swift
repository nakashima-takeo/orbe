import AppKit
import Observation
import SwiftUI

/// 本体上端（高さ 32pt）に出す行選択バナーの監視対象状態。
@Observable
@MainActor
final class DiffSelectionBannerState {
  var bucket: DiffStageBucket = .unstaged
  var count = 0
}

/// 差分の変更行を選択中だけ本体上端へ差し込む操作帯（高さ 32pt・非フォーカス）。
struct DiffSelectionBanner: View {
  let state: DiffSelectionBannerState
  let localization: LocalizationStore
  let fontResolver: ChromeFontResolver
  let onAction: (DiffStageAction.Operation) -> Void
  let onClear: () -> Void

  var body: some View {
    HStack(spacing: Theme.Layout.editorDiffSelectionBannerGap) {
      Text(summaryTitle)
        .font(Font.theme.editorDiffSelectionBanner)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .fixedSize()
      DiffSelectionPrimaryButton(title: primaryTitle) {
        onAction(state.bucket == .staged ? .unstage : .stage)
      }
      if state.bucket == .unstaged {
        EditorTextButton(
          title: localization.string(.editorScmBandDiscard), style: .plain
        ) {
          onAction(.discard)
        }
      }
      EditorTextButton(
        title: localization.string(.editorDiffClearSelection), style: .plain, action: onClear)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Layout.editorDiffSelectionBannerPadX)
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

/// 選択バナーの紫塗り主ボタン（高さ 22・角丸 6・semibold・非フォーカス）。
private struct DiffSelectionPrimaryButton: View {
  let title: String
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Text(title)
      .font(Font.theme.editorDiffSelectionBannerPrimary)
      .foregroundStyle(Color.theme.onAccent)
      .lineLimit(1)
      .fixedSize()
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

/// 行選択バナーの host。押してもフォーカスを奪わない。
final class DiffSelectionBannerHost: NSHostingView<DiffSelectionBanner> {
  override var acceptsFirstResponder: Bool { false }
}
