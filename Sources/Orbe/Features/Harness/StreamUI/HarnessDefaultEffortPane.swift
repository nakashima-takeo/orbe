import SwiftUI

struct HarnessDefaultEffortPane: View {
  let model: HarnessModelPaletteModel
  let editor: HarnessDefaultEffortEditor
  let maxHeight: CGFloat
  @State private var chromeHeight: CGFloat = 0
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        header
        if let error = editor.saveError {
          HarnessPopoverStatusBand(status: .failure(error))
        }
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        chromeHeight = $0
      }
      HarnessEffortListView(
        content: editor.content, selection: model.effortSelection,
        maxHeight: maxHeight - chromeHeight,
        onHover: { model.effortSelection.hover($0) },
        onTap: { model.tapEffort($0) })
    }
  }

  private var header: some View {
    Button {
      model.closeEfforts()
    } label: {
      HStack(spacing: Theme.Layout.harnessPopoverRowGap) {
        MarkGlyph(
          kind: .chevronLeft, width: Theme.Layout.harnessEffortBackGlyph,
          color: Color.theme.textSecondary)
        HarnessModelPairView(
          parts: .modelPair(kind: editor.kind, model: editor.model),
          font: Theme.Typography.harnessPopoverRowMono, modelColor: Color.theme.textPrimary,
          cliColor: Color.theme.harnessTextSubtle)
        Spacer(minLength: 0)
        Text(l10n.string(.harnessEffortDefaultHeading))
          .font(Font.theme.harnessPopoverRowSub)
          .foregroundStyle(Color.theme.textMuted)
          .fixedSize()
      }
      .padding(.horizontal, Theme.Layout.harnessPopoverSearchPadX)
      .padding(.vertical, Theme.Layout.harnessPopoverSearchPadY)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
    }
  }
}

struct HarnessModelRowEffortView: View {
  let effort: HarnessDefaultEffort
  let isSelected: Bool
  let onOpen: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    Button(action: onOpen) {
      HStack(spacing: Theme.Layout.harnessEffortArrowGap) {
        Text(verbatim: label)
          .font(Font.theme.harnessPopoverRowSubMono)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
        MarkGlyph(
          kind: .chevronRight, width: Theme.Layout.harnessEffortArrowGlyph,
          color: Color.theme.textSecondary
        )
        .opacity(isSelected ? 1 : 0)
      }
      .fixedSize()
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(l10n.string(.harnessEffortDefaultHeading)): \(label)")
  }

  private var label: String {
    switch effort {
    case .unset: l10n.string(.harnessEffortUnset)
    case .saved(let value): value
    }
  }
}
