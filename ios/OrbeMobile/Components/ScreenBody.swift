import SwiftUI

struct ScreenBody<Content: View>: View {
  let top: CGFloat
  let side: CGFloat
  let bottom: CGFloat
  var subject: AnyHashable?
  @ViewBuilder let content: Content

  var body: some View {
    ScrollView {
      content
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: top, leading: side, bottom: bottom, trailing: side))
    }
    .id(subject)
    .scrollDismissesKeyboard(.interactively)
    .showingNotice()
  }
}
