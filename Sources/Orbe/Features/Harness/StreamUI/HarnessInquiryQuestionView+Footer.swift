import SwiftUI

/// 質問型確認カードの下端 1 行フッター（左: 中断、右: 戻る・次へ／回答を送信）。
struct HarnessInquiryQuestionFooterView: View {
  let inquiryId: String
  let questions: [HarnessUserQuestion]
  let currentIndex: Int
  let model: HarnessInquiryDockModel

  @Environment(\.localization) private var localization
  @State private var hoveredButton: FooterButton?

  private enum FooterButton: Hashable {
    case interrupt
    case back
    case primary
  }

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      interruptButton
      Spacer(minLength: Theme.Space.step)
      HStack(spacing: Theme.Space.note) {
        if questions.count > 1, currentIndex > 0 {
          backButton
        }
        primaryButton
      }
    }
    .padding(.top, Theme.Space.hair)
  }

  private var interruptButton: some View {
    let isHovered = hoveredButton == .interrupt
    return Button {
      model.interruptFromClick(inquiryId: inquiryId)
    } label: {
      Text(localization.string(.harnessInquiryInterrupt))
        .font(Font.theme.harnessButton)
        .foregroundStyle(isHovered ? Color.theme.danger : Color.theme.textMuted)
        .padding(.horizontal, Theme.Space.step)
        .frame(height: Theme.Layout.harnessInquiryButtonHeight)
        .background(isHovered ? Color.theme.tintRed : .clear)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.leading, -Theme.Space.step)
    .onHover { updateHover(.interrupt, active: $0) }
  }

  private var backButton: some View {
    let isHovered = hoveredButton == .back
    return Button {
      model.selectQuestionTab(currentIndex - 1)
    } label: {
      Text(localization.string(.harnessInquiryBack))
        .font(Font.theme.harnessButton)
        .foregroundStyle(isHovered ? Color.theme.textPrimary : Color.theme.textMuted)
        .padding(.horizontal, Theme.Space.step)
        .frame(height: Theme.Layout.harnessInquiryButtonHeight)
        .background(
          Color.theme.surfaceInk.opacity(isHovered ? Theme.Opacity.harnessGhostHover : 0)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { updateHover(.back, active: $0) }
  }

  private var primaryButton: some View {
    let isLast = currentIndex >= questions.count - 1
    let buttonTitle = localization.string(isLast ? .harnessInquirySubmit : .harnessInquiryNext)
    let isEnabled = model.canTriggerPrimaryQuestionButton(
      inquiryId: inquiryId, questions: questions)
    let isHovered = isEnabled && hoveredButton == .primary
    return Button {
      model.triggerPrimaryQuestionButton(inquiryId: inquiryId)
    } label: {
      Text(verbatim: buttonTitle)
        .font(Font.theme.harnessButtonPrimary)
        .foregroundStyle(isEnabled ? Color.theme.onAccent : Color.theme.textMuted)
        .padding(.horizontal, Theme.Layout.harnessInquiryButtonPadX)
        .frame(height: Theme.Layout.harnessInquiryButtonHeight)
        .background(
          isEnabled
            ? (isHovered ? Color.theme.accentBright : Color.theme.accentPrimary)
            : Color.theme.bgSunken
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!isEnabled)
    .onHover { updateHover(.primary, active: $0) }
  }

  private func updateHover(_ target: FooterButton, active: Bool) {
    hoveredButton = active ? target : (hoveredButton == target ? nil : hoveredButton)
  }
}
