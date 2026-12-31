import Foundation

extension HarnessStreamModel {
  var displayedStashItems: [HarnessStashItem] {
    guard let connectingStashSeq else { return stash.items }
    return stash.items.filter { $0.seq != connectingStashSeq }
  }

  var canStashComposer: Bool { canCompose && composer.hasSubmittableText && !isRewinding }

  func stashComposer() {
    focusCoordinator.composerTextView?.confirmComposition()
    guard canStashComposer, stash.add(composer.draft, fromComposer: true) != nil else { return }
    composer.clearAfterStashing()
    let focus = focusCoordinator.activeFocus
    if focus == .dock || focus == .dockOther {
      collapseEmptyComposerIfNeeded(movingToOther: focus == .dockOther)
    }
  }

  func handleStashKey() {
    if canStashComposer {
      stashComposer()
    } else {
      openStashPopover()
    }
  }

  func openStashPopover() {
    guard !screenMode.isStatePanel, !asksTrust, !isRewinding else { return }
    actions.onOpenStashPopover()
  }

  func restoreUndelivered(_ deliveries: [HarnessDelivery]) {
    guard !deliveries.isEmpty else { return }
    let texts = deliveries.map(\.shown)
    if composer.restoreRecoveredInput(texts.joined(separator: "\n")) { return }
    stash.add(undelivered: deliveries)
  }
}
