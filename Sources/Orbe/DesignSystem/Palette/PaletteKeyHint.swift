import SwiftUI

struct PaletteKeyHint: View {
  let key: String
  let label: String

  var body: some View {
    HStack(spacing: Theme.Space.tick) {
      Text(key).foregroundStyle(Color.theme.textPrimary)
      Text(label)
    }
  }
}
