import SwiftUI

struct PaletteActionLine: View {
  enum Slot {
    case emphasis(String)
    case accent(String)
    case plain(String)
  }

  let key: String?
  let template: String
  let slots: [Slot]
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    Self.segments(template, count: slots.count).reduce(
      Text(key.map { $0 + " " } ?? "").foregroundStyle(Color.theme.textMuted)
    ) { line, segment in
      switch segment {
      case .literal(let text):
        line + Text(text).foregroundStyle(Color.theme.textMuted)
      case .slot(let index):
        line + text(for: slots[index])
      }
    }
    .font(Font.theme.meta)
    .lineLimit(1)
    .truncationMode(.tail)
  }

  private func text(for slot: Slot) -> Text {
    switch slot {
    case .emphasis(let value):
      fontResolver.text(value, base: Theme.Typography.meta).foregroundStyle(Color.theme.textPrimary)
    case .accent(let value):
      Text(value).foregroundStyle(Color.theme.accentPrimary)
    case .plain(let value):
      fontResolver.text(value, base: Theme.Typography.meta).foregroundStyle(Color.theme.textMuted)
    }
  }

  enum Segment: Equatable {
    case literal(String)
    case slot(Int)
  }

  static func segments(_ template: String, count: Int) -> [Segment] {
    var segments: [Segment] = []
    var rest = Substring(template)
    while let match = rest.firstMatch(of: #/%(\d)\$@/#) {
      let index = Int(match.output.1)! - 1
      let before = String(rest[..<match.range.lowerBound])
      if !before.isEmpty { segments.append(.literal(before)) }
      segments.append(
        (0..<count).contains(index) ? .slot(index) : .literal(String(rest[match.range])))
      rest = rest[match.range.upperBound...]
    }
    if !rest.isEmpty { segments.append(.literal(String(rest))) }
    return segments
  }
}
