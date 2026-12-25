import SwiftUI

extension EditorDockRoot {
  @ViewBuilder var changesCards: some View {
    let control = commitPopup.panel.control
    if let operation = control.cardOperation {
      ScmRunningCard(kind: operation.kind, progress: operation.progress, stop: operation.stop)
    }
    if ScmFailurePlace(control.failure, isCommitPopupOpen: commitPopup.isOpen) == .outside,
      let failure = control.failure,
      let text = ScmFailureText.card(failure, localization.language)
    {
      EditorFailureCard(text: text, dismiss: control.clearFailure)
    }
  }
}
