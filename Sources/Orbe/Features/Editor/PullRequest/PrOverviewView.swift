import SwiftUI

/// 本体に PR の案内（読み込み中・作成の入口・表示できない理由・最初の読み込みの失敗・コミットタブで PR のコミットが 0 件）を
/// 出す SwiftUI ルート（器の中の別 root なので環境は明示注入する）。PR の中身が読めているときは、本体が変更ファイルタブでは概要と
/// 全変更ファイルの差分の並び、コミットタブではコミットの一覧になるので、ここは隠れる（コミットが 0 件のときだけ案内を出す）。
/// ボタンの外を押すと面が焦点を取る。
struct PrNoticeRoot: View {
  let panel: PrPanel
  let localization: LocalizationStore
  let fontResolver: ChromeFontResolver
  /// ボタンの外を押した（pane が焦点を取る）。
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

  /// 案内の一文とボタンの間。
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

  /// 読み込みの失敗——見出しと失敗の文に「再読込」を添える。
  private func failed(_ text: String) -> some View {
    EditorMessage(title: l10n.string(.editorPrUnavailableTitle), lead: text) {
      EditorLargeButton(title: l10n.string(.editorPrRefresh), action: panel.refresh)
        .padding(.top, Self.buttonTop)
    }
  }
}
