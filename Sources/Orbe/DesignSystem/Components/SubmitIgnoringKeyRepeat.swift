import AppKit
import SwiftUI

extension View {
  func onSubmitIgnoringKeyRepeat(_ action: @escaping () -> Void) -> some View {
    onSubmit {
      guard NSApp.currentEvent.map({ $0.type == .keyDown && $0.isARepeat }) != true else { return }
      action()
    }
  }
}
