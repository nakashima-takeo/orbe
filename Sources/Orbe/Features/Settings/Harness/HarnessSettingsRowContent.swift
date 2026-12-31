import SwiftUI

struct HarnessSettingsRowContent: View {
  let title: String
  var meta: String?
  var trailingMeta: String?
  var inherited = false

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    if let meta, !meta.isEmpty {
      let metaText = metaText(meta)
      ViewThatFits(in: .horizontal) {
        titleLine { metaText.lineLimit(1) }
        VStack(alignment: .leading, spacing: Theme.Space.hair) {
          titleLine { EmptyView() }
          metaText.fixedSize(horizontal: false, vertical: true)
        }
      }
    } else {
      titleLine { EmptyView() }
    }
  }

  private func titleLine(@ViewBuilder meta: () -> some View) -> some View {
    HStack(spacing: Theme.Space.step) {
      fontResolver.text(title, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(inherited ? Color.theme.textMuted : Color.theme.textPrimary)
        .lineLimit(1)
      meta()
      Spacer(minLength: Theme.Space.tick)
      if let trailingMeta, !trailingMeta.isEmpty {
        metaText(trailingMeta).lineLimit(1).layoutPriority(1)
      }
    }
  }

  private func metaText(_ text: String) -> some View {
    fontResolver.text(text, base: Theme.Typography.meta)
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
  }
}
