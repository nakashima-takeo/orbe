import SwiftUI

struct HarnessTrustPromptView: View {
  let request: HarnessTrustRequest
  let model: HarnessTrustPromptModel
  let stream: HarnessStreamModel

  private static let bodyLineHeight: CGFloat = 1.57

  @Environment(\.localization) private var localization

  private var isGitScope: Bool { request.target.scope.kind == .git }

  var body: some View {
    HarnessDockCard(stream: stream, isBottomRounded: false) {
      HarnessDockHeading(
        title: localization.string(
          isGitScope ? .harnessTrustPromptTitleRepo : .harnessTrustPromptTitleFolder))
      HarnessDockCommandText(
        text: HarnessSettingsContext.abbreviateHomePath(request.target.worktreeRoot)
      )
      .harnessDockWell()
      Text(
        localization.string(
          isGitScope ? .harnessTrustPromptBodyRepo : .harnessTrustPromptBodyFolder)
      )
      .font(Font.theme.harnessInquirySource)
      .lineSpacing(
        Theme.Typography.harnessInquirySource.extraLeading(lineHeight: Self.bodyLineHeight)
      )
      .foregroundStyle(Color.theme.textSecondary)
      .fixedSize(horizontal: false, vertical: true)
      buttons
      if let errorMessage = model.errorMessage {
        HarnessDockErrorRow(message: errorMessage)
      }
    }
  }

  private var buttons: some View {
    WrapLayout(spacing: Theme.Space.note, lineSpacing: Theme.Space.note) {
      button(
        .trust, role: .primary,
        titleKey: request.start == .fresh
          ? .harnessTrustPromptTrustAndSend : .harnessTrustPromptTrustAndResume)
      button(.decline, role: .reject, titleKey: .harnessTrustPromptDecline)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.top, Theme.Space.hair)
  }

  private func button(
    _ choice: HarnessTrustPromptModel.Choice, role: HarnessDockButton.Role, titleKey: L10nKey
  ) -> some View {
    HarnessDockButton(
      title: localization.string(titleKey),
      role: role,
      isKeyboardSelected: stream.focusCoordinator.activeFocus == .dock
        && model.selectedChoice == choice,
      isDisabled: false
    ) {
      model.choose(choice)
    }
  }
}
