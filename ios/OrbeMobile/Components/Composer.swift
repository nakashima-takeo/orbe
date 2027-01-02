import SwiftUI

struct Composer<Header: View, Leading: View>: View {
  let placeholder: String
  @Binding var text: String
  let isSending: Bool
  let canEdit: Bool
  let canSend: Bool
  let sendLabel: String
  let focus: FocusState<Bool>.Binding?
  let header: Header?
  let leading: Leading
  let send: () async -> Void

  @Environment(\.outage) private var outage
  @FocusState private var isFocused: Bool

  init(
    placeholder: String, text: Binding<String>, isSending: Bool, canEdit: Bool = true,
    canSend: Bool = true, sendLabel: String = "送信", focus: FocusState<Bool>.Binding? = nil,
    header: Header? = EmptyView?.none, @ViewBuilder leading: () -> Leading = { EmptyView() },
    send: @escaping () async -> Void
  ) {
    self.placeholder = placeholder
    _text = text
    self.isSending = isSending
    self.canEdit = canEdit
    self.canSend = canSend
    self.sendLabel = sendLabel
    self.focus = focus
    self.header = header
    self.leading = leading()
    self.send = send
  }

  private var isEnabled: Bool { canEdit && canSend && !text.allSatisfy(\.isWhitespace) }

  var body: some View {
    VStack(spacing: 0) {
      if let header {
        header
          .clipShape(
            .rect(topLeadingRadius: 20, topTrailingRadius: 20, style: .circular)
          )
          .layoutPriority(-1)
      }
      field
        .padding(EdgeInsets(top: header == nil ? 13 : 10, leading: 17, bottom: 11, trailing: 11))
    }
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

  private var field: some View {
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
          .focused(focus ?? $isFocused)
          .disabled(!canEdit || isSending)
      }
      HStack(spacing: 0) {
        leading.padding(.leading, 2)
        Spacer(minLength: 0)
        sendButton
      }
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
    .accessibilityLabel(isSending ? "送信中" : sendLabel)
    .disabled(!isEnabled || isSending)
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
