import SwiftUI

struct MonoBox<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    content
      .textStyle(14, line: 22, isMono: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 11)
      .padding(.horizontal, 14)
      .background(Palette.surfaceCode, in: .rect(cornerRadius: 10, style: .circular))
  }
}
