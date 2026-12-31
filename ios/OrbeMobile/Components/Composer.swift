import SwiftUI

struct Composer: View {
  let placeholder: String
  let send: (String) -> Void

  @State private var text = ""

  private var instruction: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(alignment: .trailing, spacing: 6) {
      MultilineField(placeholder: placeholder, label: placeholder, text: $text)
      Button {
        send(instruction)
      } label: {
        Icon(.send, size: 18, color: Palette.onAccent)
          .frame(width: 44, height: 44)
          .background(
            Palette.accent.opacity(instruction.isEmpty ? 0.45 : 1),
            in: .rect(cornerRadius: 13, style: .circular))
      }
      .buttonStyle(RowButtonStyle())
      .accessibilityLabel("送信")
      .disabled(instruction.isEmpty)
    }
    .padding(EdgeInsets(top: 13, leading: 17, bottom: 11, trailing: 11))
    .background {
      RoundedRectangle(cornerRadius: 20, style: .circular)
        .fill(Palette.composer)
        .shadow(color: .black.opacity(0.42), radius: 14, y: 12)
    }
    .overlay {
      RoundedRectangle(cornerRadius: 20, style: .circular)
        .strokeBorder(Palette.inputBorder, lineWidth: 1)
    }
  }
}

struct MultilineField: View {
  let placeholder: String
  let label: String
  @Binding var text: String

  var body: some View {
    TextField(
      label, text: $text, prompt: Text(placeholder).foregroundStyle(Palette.textMuted),
      axis: .vertical
    )
    .lineLimit(2...6)
    .textStyle(16, line: 24)
    // TextField は、同じ lineHeight の Text より文字を 1pt 上に置く。
    .offset(y: 1)
    .foregroundStyle(Palette.text)
    .frame(minHeight: 48, alignment: .top)
    .accessibilityLabel(label)
  }
}
