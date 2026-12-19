import Foundation

/// `HarnessStreamModel` の 0 ターン目（ドラフト・初回接続中・初回失敗）の状態同期と操作。
extension HarnessStreamModel {
  /// 初回接続中の仮の発話カードの ID。
  static let freshPendingInputItemId = "fresh-pending-input"

  /// 初回接続の開始時刻（ライブキャップの経過秒の起点）。
  var connectingStartedAt: Date? {
    if let preview = previewSource { return preview.connectingStartedAt }
    return boundBody?.connectingStartedAt
  }

  func applyFreshState(from body: HarnessTabBody) {
    guard let draft = body.draftConfig, let environment = body.draftEnvironment else {
      applyFreshState(
        presentation: nil, isConnecting: false, isFailure: false, pendingFirstInput: nil)
      return
    }
    applyFreshState(
      presentation: HarnessDraftPresentation(
        draft: draft, environment: environment, connectingTarget: body.connectingTarget),
      isConnecting: body.isConnecting,
      isFailure: !body.isConnecting && body.connectFailure != nil,
      pendingFirstInput: body.pendingFirstInput)
  }

  func applyFreshState(
    presentation: HarnessDraftPresentation?,
    isConnecting: Bool,
    isFailure: Bool,
    pendingFirstInput: String?
  ) {
    if draftPresentation != presentation { draftPresentation = presentation }
    if isFreshConnecting != isConnecting { isFreshConnecting = isConnecting }
    if isFreshFailure != isFailure { isFreshFailure = isFailure }
    if isConnecting, let pendingFirstInput, !pendingFirstInput.isEmpty {
      inFlightFreshFirstInput = pendingFirstInput
    }
  }

  /// 接続の失敗・中断で戻った未送信の初回入力を入力欄へ戻し、失敗中に限り自動再接続の照合用に控える。
  func applyRecoveredUnsentFirstInput(_ recovered: String?) {
    if let recovered {
      composer.forceRestoreUnsentFirstInput(recovered)
    }
    if !isFreshFailure {
      recoveredFreshFailureInput = nil
    } else if let recovered {
      recoveredFreshFailureInput = recovered
    }
  }

  /// 初回失敗の入力欄が、戻した原文のまま送り直せる状態か。
  var canAutoSubmitOnFreshRetry: Bool {
    isFreshFailure
      && !composer.isComposing
      && recoveredFreshFailureInput != nil
      && composer.draft == recoveredFreshFailureInput
      && composer.hasSubmittableText
  }

  /// アダプタ導入後の自動再接続で送り直す原文。送り直せないときは `nil`。
  func autoRetryFreshInput() -> String? {
    guard canAutoSubmitOnFreshRetry else { return nil }
    let raw = composer.draft
    guard HarnessSlashCommandParser.parseModelCommand(raw) == nil else { return nil }
    return raw
  }

  /// 自動再接続が始まったあとの入力欄の後片付け。
  func clearComposerForAutoRetry() {
    composer.clearAfterSubmit()
    recoveredFreshFailureInput = nil
  }

  /// 初回失敗のバナーを閉じてドラフトへ戻る（入力欄の内容は保つ）。
  func returnToDraft() {
    guard isFreshFailure else { return }
    actions.onReturnToDraft()
  }

  /// ドラフトの CLI を切り替え、入力欄の焦点を保つ。
  func selectDraftCLI(_ kind: HarnessAgentKind) {
    guard canCompose, !isLive else { return }
    actions.onSelectDraftCLI(kind)
    usageStore?.refreshIfStale(kinds: [kind])
    focusComposer()
  }

  /// ドラフト・初回失敗での送信。`/model <id>` は接続せずドラフトのモデルへ反映する。
  func submitFreshComposer(raw: String) {
    if case .setModel(let model) = HarnessSlashCommandParser.parseModelCommand(raw) {
      if let kind = draftPresentation?.kind, HarnessCatalogIdentifier.isValidModelName(model) {
        composer.clearAfterSubmit()
        recoveredFreshFailureInput = nil
        actions.onSetDraftModel(model, kind)
      } else {
        openModelPalette()
      }
      return
    }
    if actions.onSubmitFreshFirstInput(raw) {
      composer.clearAfterSubmit()
      recoveredFreshFailureInput = nil
    }
  }
}
