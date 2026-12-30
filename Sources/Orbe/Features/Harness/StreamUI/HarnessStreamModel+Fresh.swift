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
        presentation: nil, isConnecting: false, isFailure: false, pendingFirstInput: nil,
        failedFirstInput: nil)
      return
    }
    applyFreshState(
      presentation: HarnessDraftPresentation(
        draft: draft, environment: environment, connectingTarget: body.connectingTarget),
      isConnecting: body.isConnecting,
      isFailure: !body.isConnecting && body.connectFailure != nil,
      pendingFirstInput: body.pendingFirstInput,
      failedFirstInput: body.failedFirstInput)
  }

  func applyFreshState(
    presentation: HarnessDraftPresentation?,
    isConnecting: Bool,
    isFailure: Bool,
    pendingFirstInput: HarnessHumanInput?,
    failedFirstInput: HarnessHumanInput?
  ) {
    if draftPresentation != presentation { draftPresentation = presentation }
    if isFreshConnecting != isConnecting { isFreshConnecting = isConnecting }
    if isFreshFailure != isFailure { isFreshFailure = isFailure }
    let failedInput = isFailure ? failedFirstInput : nil
    if failedFreshInput != failedInput { failedFreshInput = failedInput }
    if isConnecting, let pendingFirstInput {
      inFlightFreshFirstInput = pendingFirstInput.text
    }
    let connectingSeq = isConnecting ? pendingFirstInput?.stashSeq : nil
    if connectingStashSeq != connectingSeq { connectingStashSeq = connectingSeq }
  }

  func applyRecoveredUnsentFirstInput(_ recovered: HarnessHumanInput?) {
    guard let recovered, recovered.origin == .composer else { return }
    composer.forceRestoreUnsentFirstInput(recovered.text)
  }

  var canRetryFreshInput: Bool {
    guard let seq = failedFreshInput?.stashSeq else { return composer.hasSubmittableText }
    return stash.item(seq: seq) != nil
  }

  func retryFreshInput() {
    guard let seq = failedFreshInput?.stashSeq else { return submitComposer() }
    if let item = stash.item(seq: seq) { submit(.stash(item)) }
  }

  func isEditing(_ input: HarnessHumanInput, editedStashSeq: Int?) -> Bool {
    switch input.origin {
    case .composer:
      composer.isComposing || !composer.hasSubmittableText || composer.draft != input.text
    case .stash(let seq):
      editedStashSeq == seq
    }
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
