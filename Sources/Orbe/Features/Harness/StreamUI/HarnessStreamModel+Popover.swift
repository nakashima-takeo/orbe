import Foundation

/// カード直結ポップオーバーの入口と、閉じたあとに失敗した親 CLI 切替の一時エラー。
extension HarnessStreamModel {
  /// 常時 Usage フッター帯と詳細 Usage ポップオーバーの接続口。
  var usageTarget: HarnessUsageTarget { .fromStream(self) }

  func openUsagePopover() {
    guard usageStore != nil else { return }
    actions.onOpenUsagePopover()
  }

  /// 一時エラーを上部バナーとして示す形（無ければ `nil`）。
  var transientHandoffBanner: HarnessStreamBanner? {
    transientHandoffError.map {
      HarnessStreamBanner(
        tone: .danger, isConnecting: false, message: .raw($0),
        primaryAction: nil, secondaryActions: [], dismissAction: .dismissTransientError)
    }
  }

  /// 閉じたあとに失敗した親 CLI 切替の理由を示す。
  func presentTransientHandoffError(_ reason: String) {
    transientHandoffError = HarnessTextSanitizer.sanitizeErrorMessage(
      reason, fallback: localization.string(.harnessModelPaletteErrorFallback))
  }

  /// 一時エラーを消す。バナー内に焦点があれば、今見えている着地先へ同期で退避する。
  func clearTransientHandoffError() {
    guard transientHandoffError != nil else { return }
    focusCoordinator.evacuateOtherInBanner(
      in: boundBody?.hostView, canCompose: canCompose, hasActiveInquiry: hasActiveInquiry,
      showsComposerInput: showsComposerInput)
    transientHandoffError = nil
  }
}
