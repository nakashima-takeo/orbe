import SwiftUI

struct DiffView: View {
  let diff: Diff

  @State private var width: CGFloat = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Text(diff.path)
          .foregroundStyle(Palette.textSecondary)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let changes = diff.changes {
          if changes.added > 0 { Text("+\(changes.added)").foregroundStyle(Palette.added) }
          if changes.removed > 0 { Text("−\(changes.removed)").foregroundStyle(Palette.removed) }
        }
      }
      .textStyle(13, line: 19.5, isMono: true)
      if let changes = diff.changes {
        rows(changes.rows)
      } else {
        Text("差分が大きいため表示を省略しました。")
          .textStyle(14, line: 21)
          .foregroundStyle(Palette.textSecondary)
      }
    }
  }

  private func rows(_ rows: [Diff.Row]) -> some View {
    ScrollView(.horizontal) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(rows.enumerated(), id: \.offset) { _, row in DiffLine(row: row) }
      }
      .fixedSize()
      .frame(minWidth: width, alignment: .leading)
      .background {
        VStack(spacing: 0) {
          ForEach(rows.enumerated(), id: \.offset) { _, row in row.fill }
        }
      }
      .padding(.vertical, 6)
    }
    .scrollIndicators(.hidden)
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      width = $0
    }
    .background(Palette.surfaceFaint)
    .clipShape(.rect(cornerRadius: 10, style: .circular))
  }
}

private struct DiffLine: View {
  let row: Diff.Row

  var body: some View {
    HStack(spacing: 0) {
      Text(row.sign)
        .foregroundStyle(row.signColor)
        .frame(width: 18)
        .padding(.leading, 7)
      Text(row.text)
        .foregroundStyle(row.isCode ? Palette.text : Palette.textMuted)
        .padding(.trailing, 12)
    }
    .textStyle(13, line: 22, isMono: true)
    .frame(height: 22)
  }
}

extension Diff.Row {
  fileprivate var sign: String {
    switch self {
    case .context: " "
    case .added: "+"
    case .removed: "−"
    case .skipped: "⋯"
    }
  }

  fileprivate var text: String {
    switch self {
    case .context(let text), .added(let text), .removed(let text): text
    case .skipped(let count): "\(count) 行省略"
    }
  }

  fileprivate var isCode: Bool {
    if case .skipped = self { false } else { true }
  }

  fileprivate var signColor: Color {
    switch self {
    case .added: Palette.added
    case .removed: Palette.removed
    case .context, .skipped: Palette.textMuted
    }
  }

  fileprivate var fill: Color {
    switch self {
    case .added: Palette.added.opacity(0.12)
    case .removed: Palette.removed.opacity(0.12)
    case .context, .skipped: .clear
    }
  }
}
