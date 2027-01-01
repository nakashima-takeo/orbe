import SwiftUI

struct ScreenHeader<Title: View>: View {
  @ViewBuilder let title: Title

  @Environment(AppState.self) private var state

  var body: some View {
    HStack(spacing: 4) {
      Button {
        _ = state.path.popLast()
      } label: {
        Icon(.back, size: 20, color: Palette.textSecondary).frame(width: 44, height: 44)
      }
      .buttonStyle(RowButtonStyle())
      .accessibilityLabel("戻る")
      title.frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(minHeight: 48)
    .padding(EdgeInsets(top: 2, leading: 6, bottom: 6, trailing: 20))
  }
}

extension ScreenHeader where Title == PlainTitle {
  init(_ text: String) {
    self.init { PlainTitle(text: text) }
  }
}

extension ScreenHeader where Title == WorkspaceTitle {
  init(_ header: Detail.Header) {
    self.init { WorkspaceTitle(header: header) }
  }
}

struct PlainTitle: View {
  let text: String

  var body: some View {
    Text(text)
      .textStyle(17, line: 24, weight: .semibold)
      .accessibilityAddTraits(.isHeader)
  }
}

struct WorkspaceTitle: View {
  let header: Detail.Header

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        HStack(spacing: 9) {
          if let state = header.state { StatusGlyph(kind: state.glyph, size: 16) }
          Text(header.workspace.isEmpty ? " " : header.workspace)
            .textStyle(16, line: 22, weight: .semibold, isMono: true)
            .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if let agent = header.agent {
          Text(agent)
            .textStyle(14, line: 21, weight: .semibold, isMono: true)
            .foregroundStyle(Palette.accentBright)
        }
      }
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(header.title)
          .textStyle(14, line: 20)
          .foregroundStyle(Palette.textSecondary)
        MacLabel(name: header.mac)
      }
    }
    .lineLimit(1)
  }
}

struct MacLabel: View {
  let name: String?

  var body: some View {
    if let name {
      Spacer(minLength: 10)
      Text(name)
        .textStyle(13, line: 20)
        .foregroundStyle(Palette.textMuted)
        .fixedSize()
    }
  }
}
