import Foundation

extension HarnessStreamModel {
  var nextSendableQueuedInput: HarnessQueuedInput? { queuedHumanInputs.first(where: canSendNow) }

  var sendsQueuedInputByReturn: Bool {
    canCompose && showsComposerInput && !composer.hasSubmittableText && !composer.isComposing
      && activePopoverKind != .queue && nextSendableQueuedInput != nil
  }

  func canSendNow(_ input: HarnessQueuedInput) -> Bool {
    input.isSendNowTarget && (input.isRestored ? !isRewinding : acceptsSteering)
  }

  func sendNow(_ inputId: UUID) {
    guard let input = queuedHumanInputs.first(where: { $0.id == inputId }), canSendNow(input)
    else { return }
    prepareToSendToRoot()
    boundBody?.sendQueuedNow(inputId)
  }

  func openQueuePopover() {
    guard showsQueuedInputs, queuedHumanInputs.count > 1 else { return }
    actions.onOpenQueuePopover()
  }

  func openQueuePopoverFromEmptyComposer() -> Bool {
    guard canCompose, !composer.hasSubmittableText, showsQueuedInputs, queuedHumanInputs.count > 1
    else { return false }
    actions.onOpenQueuePopover()
    return true
  }
}
