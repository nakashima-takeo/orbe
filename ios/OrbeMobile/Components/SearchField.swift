import SwiftUI

struct SearchField: View {
  let prompt: String
  @Binding var text: String

  @FocusState private var isFocused: Bool

  var body: some View {
    TextField(
      prompt, text: $text, prompt: Text(prompt).foregroundStyle(Palette.textMuted)
    )
    .font(Font(UIFont.text(16)))
    .foregroundStyle(Palette.text)
    .submitLabel(.search)
    .autocorrectionDisabled()
    .textInputAutocapitalization(.never)
    .focused($isFocused)
    .padding(.horizontal, 14)
    .frame(minHeight: 44)
    .background(Palette.field, in: .rect(cornerRadius: 13, style: .circular))
    .contentShape(.rect)
    .onTapGesture { isFocused = true }
    .padding(.horizontal, 14)
  }
}
