import SwiftUI

struct Composer: View {
  let placeholder: String
  @Binding var text: String
  let isSending: Bool
  var canEdit = true
  var canSend = true
  var dismissing: StartRef?
  let send: () async -> Void

  @Environment(\.outage) private var outage

  private var isEnabled: Bool { canEdit && canSend && !text.allSatisfy(\.isWhitespace) }

  var body: some View {
    VStack(alignment: .trailing, spacing: 6) {
      if isSending, outage != nil {
        // 無効にした TextField では、文を選択できない。
        Text(text)
          .lineLimit(2...6)
          .textStyle(16, line: 24)
          .foregroundStyle(Palette.text)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)
      } else {
        MultilineField(placeholder: placeholder, label: placeholder, text: $text)
          .disabled(!canEdit || isSending)
      }
      HStack(spacing: 0) {
        if let dismissing {
          DismissButton(title: "削除", start: dismissing, color: Palette.textSecondary)
            .padding(.leading, 2)
          Spacer(minLength: 0)
        }
        sendButton
      }
      .disabled(isSending)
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

  private var sendButton: some View {
    Button {
      Task { await send() }
    } label: {
      Icon(.send, size: 18, color: Palette.onAccent)
        .sending(isSending)
        .padding(.horizontal, 13)
        .frame(height: 44)
        .background(
          Palette.accent.opacity(isEnabled && !isSending ? 1 : 0.45),
          in: .rect(cornerRadius: 13, style: .circular))
    }
    .buttonStyle(RowButtonStyle())
    .accessibilityLabel(isSending ? "送信中" : "送信")
    .disabled(!isEnabled)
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
