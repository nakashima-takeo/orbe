import Foundation

/// 初回接続に失敗したあと、再試行と自動再接続がやり直す送信。別の文へは振り替えない。
enum HarnessFreshRetryTarget: Equatable {
  /// 入力欄の文。`original` は失敗したときの原文（自動再接続で送り直してよいかの照合に使う）。
  case composer(original: String?)
  case stash(HarnessStashItem)
  /// 対象の Stash が取り除かれた。
  case removedStash
}

/// `HarnessStreamModel` の 0 ターン目（ドラフト・初回接続中・初回失敗）の状態同期と操作。
extension HarnessStreamModel {
  /// 初回接続中の仮の発話カードの ID。
  static let freshPendingInputItemId = "fresh-pending-input"

  /// 初回接続の開始時刻（進行中表示の経過秒の起点）。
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
    pendingFirstInput: HarnessHumanInput?
  ) {
    if draftPresentation != presentation { draftPresentation = presentation }
    if isFreshConnecting != isConnecting { isFreshConnecting = isConnecting }
    if isFreshFailure != isFailure { isFreshFailure = isFailure }
    if isConnecting, let pendingFirstInput {
      inFlightFreshFirstInput = pendingFirstInput.text
    }
    let connectingSeq = isConnecting ? pendingFirstInput?.stashSeq : nil
    if connectingStashSeq != connectingSeq { connectingStashSeq = connectingSeq }
  }

  /// 接続の失敗・中断で戻った未送信の初回入力を出どころへ戻し、失敗中はやり直す対象として覚える。
  /// Stash の項目は送信中も `stash` に残っているため、戻す操作を要しない。
  func applyRecoveredUnsentFirstInput(_ recovered: HarnessHumanInput?) {
    if let recovered, recovered.origin == .composer {
      composer.forceRestoreUnsentFirstInput(recovered.text)
    }
    let target: HarnessFreshRetryTarget
    if !isFreshFailure {
      target = .composer(original: nil)
    } else if let recovered {
      switch recovered.origin {
      case .composer: target = .composer(original: recovered.text)
      case .stash(let seq): target = .stash(HarnessStashItem(seq: seq, text: recovered.text))
      }
    } else {
      return
    }
    if freshRetryTarget != target { freshRetryTarget = target }
  }

  /// 失敗した初回送信をやり直せるか。
  var canRetryFreshInput: Bool {
    switch freshRetryTarget {
    case .composer: composer.hasSubmittableText
    case .stash: true
    case .removedStash: false
    }
  }

  /// 失敗した初回送信をやり直す。Stash 由来なら今の本文を送る。
  func retryFreshInput() {
    switch freshRetryTarget {
    case .composer:
      submitComposer()
    case .stash(let failed):
      if let item = stash.item(seq: failed.seq) { submit(.stash(item)) }
    case .removedStash:
      break
    }
  }

  /// アダプタ導入後の自動再接続で送り直す入力。失敗したときの原文から変わったもの・変換中や編集中のものは
  /// 書きかけとみなし、`nil` を返す。
  func autoRetryFreshInput(editingStashSeq: Int?) -> HarnessHumanInput? {
    guard isFreshFailure else { return nil }
    let input: HarnessHumanInput
    switch freshRetryTarget {
    case .composer(let original):
      guard !composer.isComposing, composer.hasSubmittableText, composer.draft == original else {
        return nil
      }
      input = .composer(composer.draft)
    case .stash(let failed):
      guard editingStashSeq != failed.seq, stash.item(seq: failed.seq) == failed else { return nil }
      input = .stash(failed)
    case .removedStash:
      return nil
    }
    return HarnessSlashCommandParser.parseModelCommand(input.text) == nil ? input : nil
  }

  /// 初回接続が始まったあとの入力欄の後片付け（Stash 由来なら入力欄に触れない）。
  func clearComposerAfterFreshStart(of input: HarnessHumanInput) {
    if input.origin == .composer { composer.clearAfterSubmit() }
  }

  /// 初回失敗のバナーを閉じてドラフトへ戻る（入力欄の内容は保つ）。
  func returnToDraft() {
    guard isFreshFailure else { return }
    actions.onReturnToDraft()
  }

  /// ドラフト・初回失敗での送信。`/model <id>` は接続せずドラフトのモデルへ反映する。
  func submitFresh(_ input: HarnessHumanInput) -> Bool {
    if case .setModel(let model) = HarnessSlashCommandParser.parseModelCommand(input.text) {
      if let kind = draftPresentation?.kind, HarnessIdentifier.isValidModelName(model) {
        consume(input)
        actions.onSetDraftModel(model, kind)
      } else {
        openModelPalette()
      }
      return true
    }
    guard actions.onSubmitFreshFirstInput(input) else { return false }
    clearComposerAfterFreshStart(of: input)
    return true
  }
}
