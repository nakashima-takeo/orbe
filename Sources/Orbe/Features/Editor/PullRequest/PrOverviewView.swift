import SwiftUI

struct PrNoticeRoot: View {
  let panel: PrPanel
  let localization: LocalizationStore
  let fontResolver: ChromeFontResolver
  var onPress: () -> Void = {}

  var body: some View {
    PrNoticeContent(panel: panel)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      .onTapGesture(perform: onPress)
      .environment(\.localization, localization)
      .environment(\.chromeFontResolver, fontResolver)
  }
}

private struct PrNoticeContent: View {
  let panel: PrPanel
  @Environment(\.localization) private var l10n

  private static let buttonTop: CGFloat = 12

  var body: some View {
    switch panel.pullRequest.answer {
    case .reading: Color.clear
    case .noPullRequest(let creation):
      let published = creation.published != .no
      EditorMessage(
        title: l10n.string(.editorPrNone),
        lead: l10n.string(published ? .editorPrNoneLead : .editorPrPublishFirst)
      ) {
        EditorLargeButton(
          title: l10n.string(.editorPrCreate), ground: .accent, isEnabled: published,
          action: panel.createPullRequest
        )
        .padding(.top, Self.buttonTop)
      }
    case .unavailable(.failed(let failure)):
      failed(PrPanelText.unavailable(.failed(failure), l10n))
    case .unavailable(let reason):
      EditorMessage(
        title: l10n.string(.editorPrUnavailableTitle),
        lead: PrPanelText.unavailable(reason, l10n))
    case .pullRequest(let state):
      if let content = state.content {
        if panel.tab == .commits, content.commits.isEmpty {
          EditorMessage(title: l10n.string(.editorScmNoCommits))
        } else {
          Color.clear
        }
      } else if let failure = PrPanelText.failure(of: panel, state, l10n) {
        failed(failure)
      } else {
        Color.clear
      }
    }
  }

  private func failed(_ text: String) -> some View {
    EditorMessage(title: l10n.string(.editorPrUnavailableTitle), lead: text) {
      EditorLargeButton(title: l10n.string(.editorPrRefresh), action: panel.refresh)
        .padding(.top, Self.buttonTop)
    }
  }
}
