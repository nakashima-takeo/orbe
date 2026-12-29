import SwiftUI

extension EditorDockRoot {
  @ViewBuilder var pullRequestCards: some View {
    let cards = PrFailureCards.cards(
      of: reviewPopup.pullRequest, reviewIsOpen: reviewPopup.isOpen, localization)
    ForEach(cards, id: \.kind) { card in
      EditorFailureCard(text: card.text, dismiss: card.dismiss)
    }
  }
}
