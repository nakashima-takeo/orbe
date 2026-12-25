import AppKit
import SwiftUI

@MainActor
protocol EditorPopupOwner: AnyObject {
  func popupContent() -> AnyView
  func popupDidOpen()
  func popupWillClose(_ dismissal: EditorDismissal)
  func popupKeyEquivalent(_ event: NSEvent) -> Bool
}

@MainActor @Observable
final class EditorPopup {
  private(set) var isOpen = false
  private(set) var openCount = 0
  @ObservationIgnored private(set) weak var owner: EditorPopupOwner?
  @ObservationIgnored var onOpen: () -> Void = {}
  @ObservationIgnored var onClose: (EditorDismissal) -> Void = { _ in }

  func open(_ owner: EditorPopupOwner) {
    guard !isOpen else { return }
    self.owner = owner
    openCount += 1
    isOpen = true
    onOpen()
    owner.popupDidOpen()
  }

  func close(_ dismissal: EditorDismissal) {
    guard isOpen else { return }
    owner?.popupWillClose(dismissal)
    isOpen = false
    owner = nil
    onClose(dismissal)
  }

  func toggle(_ owner: EditorPopupOwner) {
    if isOpen {
      close(.toggle)
    } else {
      open(owner)
    }
  }

  func keyEquivalent(_ event: NSEvent) -> Bool {
    guard isOpen, let owner else { return false }
    return owner.popupKeyEquivalent(event)
  }
}
