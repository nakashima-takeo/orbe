import SwiftUI

struct AboveKeyboard<Content: View>: View {
  @ViewBuilder let content: Content

  @State private var isKeyboardShown = false

  var body: some View {
    VStack(spacing: 0) { content }
      .padding(.bottom, isKeyboardShown ? 8 : 0)
      .animation(.easeOut(duration: 0.25), value: isKeyboardShown)
      .onReceive(
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
      ) { _ in isKeyboardShown = true }
      .onReceive(
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
      ) { _ in isKeyboardShown = false }
  }
}
