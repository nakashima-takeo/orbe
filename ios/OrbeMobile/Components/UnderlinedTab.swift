import SwiftUI

struct UnderlinedTab<Accessory: View>: View {
  let title: String
  let isSelected: Bool
  @ViewBuilder let accessory: Accessory

  var body: some View {
    HStack(spacing: 6) {
      Text(title)
        .textStyle(15, line: 23, weight: .semibold)
        .foregroundStyle(isSelected ? Palette.text : Palette.textMuted)
      accessory
    }
    .fixedSize()
    .frame(minHeight: 44)
    .overlay(alignment: .bottom) {
      if isSelected { Palette.accent.frame(height: 2) }
    }
  }
}
