import SwiftUI

struct MacBadge: View {
  enum Placement {
    case chrome(receded: Bool)
    case row
    case menuBar
  }

  let name: String
  let placement: Placement

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    MaxWidthLayout(maxWidth: maxWidth) {
      HStack(spacing: 5) {
        MarkGlyph(kind: .mac, width: 11, color: ink)
        fontResolver.text(name, base: base)
          .font(Font(base))
          .foregroundStyle(ink)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      .padding(.horizontal, 9)
      .frame(height: height)
      .background(Capsule().fill(ground))
    }
  }

  private var base: NSFont {
    switch placement {
    case .chrome: Theme.Typography.paneRow
    case .row, .menuBar: Theme.Typography.meta
    }
  }

  private var height: CGFloat {
    switch placement {
    case .chrome: 18
    case .row, .menuBar: 16
    }
  }

  private var maxWidth: CGFloat {
    switch placement {
    case .chrome, .row: 160
    case .menuBar: 110
    }
  }

  private var ink: Color {
    if case .chrome(receded: true) = placement { return Color.theme.textMuted }
    return Color.theme.accentBright
  }

  private var ground: Color {
    switch placement {
    case .chrome(receded: true): Color.theme.plainPillFill
    case .chrome(receded: false), .row: Color.theme.tintAccent
    case .menuBar: Color.theme.accentPrimary.opacity(0.22)
    }
  }
}
