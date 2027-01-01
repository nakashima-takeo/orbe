import SwiftUI

struct DismissButton: View {
  let title: String
  let start: StartRef
  var color = Palette.accentBright

  @Environment(AppState.self) private var state

  var body: some View {
    TextButton(title: title, color: color) { await state.dismiss(start) }
      .disabled(state.isInProgress(.dismiss(start)))
  }
}

struct TextButton: View {
  let title: String
  var color = Palette.accentBright
  let action: () async -> Void

  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    Button {
      Task { await action() }
    } label: {
      Text(title)
        .textStyle(15, line: 23)
        .foregroundStyle(isEnabled ? color : Palette.textMuted)
        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
    }
    .buttonStyle(RowButtonStyle())
  }
}
