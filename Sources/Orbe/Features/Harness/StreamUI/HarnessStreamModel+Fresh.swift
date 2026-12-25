import Foundation

extension HarnessStreamModel {
  static let freshPendingInputItemId = "fresh-pending-input"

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
    if !isFailure, failedFreshInput != nil { failedFreshInput = nil }
    if isConnecting, let pendingFirstInput {
      inFlightFreshFirstInput = pendingFirstInput.text
    }
    let connectingSeq = isConnecting ? pendingFirstInput?.stashSeq : nil
    if connectingStashSeq != connectingSeq { connectingStashSeq = connectingSeq }
  }

  func applyRecoveredUnsentFirstInput(_ recovered: HarnessHumanInput?) {
    guard let recovered else { return }
    if recovered.origin == .composer { composer.forceRestoreUnsentFirstInput(recovered.text) }
    if isFreshFailure { failedFreshInput = recovered }
  }

  var canRetryFreshInput: Bool {
    guard let seq = failedFreshInput?.stashSeq else { return composer.hasSubmittableText }
    return stash.item(seq: seq) != nil
  }

  func retryFreshInput() {
    guard let seq = failedFreshInput?.stashSeq else { return submitComposer() }
    if let item = stash.item(seq: seq) { submit(.stash(item)) }
  }

  func autoRetryFreshInput(editingStashSeq: Int?) -> HarnessHumanInput? {
    guard let failed = failedFreshInput else { return nil }
    let isUnchanged =
      switch failed.origin {
      case .composer:
        !composer.isComposing && composer.hasSubmittableText && composer.draft == failed.text
      case .stash(let seq):
        editingStashSeq != seq && stash.item(seq: seq)?.text == failed.text
      }
    guard isUnchanged, HarnessSlashCommandParser.parseModelCommand(failed.text) == nil else {
      return nil
    }
    return failed
  }

  func clearComposerAfterFreshStart(of input: HarnessHumanInput) {
    if input.origin == .composer { composer.clearAfterSubmit() }
  }

  func returnToDraft() {
    guard isFreshFailure else { return }
    actions.onClearConnectFailure()
  }

  func startTrusting(_ request: HarnessTrustRequest) -> String? {
    do { try actions.onTrustRepository(request.target.scope) } catch {
      return HarnessSettingsContext.sanitizedStoreError(error, l10n: localization)
    }
    switch request.start {
    case .fresh: sendFailedFreshInput()
    case .resume: actions.onRetryConnect()
    }
    return nil
  }

  private func sendFailedFreshInput() {
    let input =
      switch failedFreshInput?.origin {
      case .composer: failedFreshInput
      case .stash(let seq): stash.item(seq: seq).map(HarnessHumanInput.stash)
      case nil: nil as HarnessHumanInput?
      }
    guard let input else { return returnToDraft() }
    _ = submitFresh(input)
  }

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
