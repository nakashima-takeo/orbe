import AppKit
import SwiftUI

@MainActor @Observable
final class PrReviewPopup: EditorPopupOwner {
  let pullRequest: BranchPullRequest
  @ObservationIgnored let popup: EditorPopup
  private(set) var openedState: PullRequestState?
  var composition = ""
  @ObservationIgnored var onReveal: (PullRequestState.PendingComment) -> Void = { _ in }
  @ObservationIgnored var onOpenURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
  @ObservationIgnored weak var field: MessageTextView?
  @ObservationIgnored private var wantsFocus = false

  init(pullRequest: BranchPullRequest, popup: EditorPopup) {
    self.pullRequest = pullRequest
    self.popup = popup
  }

  var state: PullRequestState? { pullRequest.state }

  var isAvailable: Bool { state?.isOpenPullRequest == true }

  var canOpen: Bool { isAvailable && state?.reviewEvents.isEmpty == false }

  var isOpen: Bool { popup.isOpen && popup.owner === self }

  func toggle() {
    guard isOpen || canOpen else { return }
    popup.toggle(self)
  }

  func requestOpen() {
    guard canOpen, !popup.isOpen else { return }
    popup.open(self)
  }

  var canSubmit: Bool { openedState?.canSubmitReview(composing: composition) ?? false }

  @discardableResult
  func submit() -> Bool {
    confirmComposition()
    guard let state = openedState else { return false }
    return state.submitReview { [weak self, weak state] passed in
      guard passed, let self, let state, isOpen, openedState === state else { return }
      popup.close(.owner)
    }
  }

  func press(_ comment: PullRequestState.PendingComment) {
    guard comment.isPlaceable else { return openOnGitHub() }
    popup.close(.owner)
    onReveal(comment)
  }

  func openOnGitHub() {
    guard let url = (openedState ?? state)?.content.flatMap({ URL(string: $0.url) }) else { return }
    onOpenURL(url)
  }

  func escape() {
    popup.close(.escape)
  }

  func pullRequestDidChange() {
    guard isOpen, openedState !== state || !isAvailable else { return }
    popup.close(.itemGone)
  }

  func applyFocus() {
    guard wantsFocus, let field, let window = field.window else { return }
    wantsFocus = false
    window.makeFirstResponder(field)
  }

  func confirmComposition() {
    field?.confirmComposition()
  }

  func popupContent() -> AnyView {
    guard let state = openedState else { return AnyView(EmptyView()) }
    return AnyView(PrReviewPopupView(popup: self, state: state))
  }

  func popupDidOpen() {
    openedState = state
    wantsFocus = true
    applyFocus()
  }

  func popupWillClose(_ dismissal: EditorDismissal) {
    confirmComposition()
    composition = ""
    wantsFocus = false
    openedState = nil
  }

  func popupKeyEquivalent(_ event: NSEvent) -> Bool {
    guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command]
    else { return false }
    switch event.specialKey {
    case .carriageReturn?, .enter?, .newline?:
      if event.isARepeat { return true }
      if !submit() { SystemBeep.ring() }
      return true
    default:
      return false
    }
  }
}
