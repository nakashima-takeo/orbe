import SwiftUI

struct WorkspaceSwitcherRow: View {
  let name: String
  let rollup: [(state: String, count: Int)]
  let path: String

  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.agentIconResolver) private var iconResolver

  var body: some View {
    HStack(spacing: 0) {
      fontResolver.text(name, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .layoutPriority(1)
      chips
        .padding(.leading, Theme.Space.span)
      Spacer(minLength: 0)
      fontResolver.text(path, base: Theme.Typography.meta)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.tail)
    }
  }

  private var chips: some View {
    HStack(spacing: 10) {
      ForEach(statusSegments(rollup)) { seg in
        HStack(spacing: Theme.Space.hair) {
          StatusGlyphView(kind: seg.kind, size: 12, symbol: iconResolver.symbol(for: seg.kind))
          if seg.count != 1 {
            Text("×\(seg.count)")
              .font(.system(size: 12, weight: .regular, design: .monospaced))
              .tracking(2)
              .foregroundStyle(Color.theme.statusText)
          }
        }
      }
    }
    .fixedSize()
  }
}
