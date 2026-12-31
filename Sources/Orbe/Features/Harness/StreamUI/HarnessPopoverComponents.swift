import SwiftUI

struct HarnessPopoverKeyCapture: ViewModifier {
  let hasField: Bool
  let isEditing: Bool
  let onMove: (Int) -> Void
  let onJump: (Int) -> Void
  let onActivate: () -> Void
  let onForward: (() -> Void)?
  let onBack: (() -> Void)?
  let onEscape: () -> Void

  func body(content: Content) -> some View {
    content
      .onKeyPress { press in
        guard !isEditing else { return .ignored }
        switch press.key {
        case .upArrow:
          if press.modifiers.contains(.command) { onJump(-1) } else { onMove(-1) }
          return .handled
        case .downArrow:
          if press.modifiers.contains(.command) { onJump(1) } else { onMove(1) }
          return .handled
        case .rightArrow:
          guard let onForward else { return .ignored }
          onForward()
          return .handled
        case .leftArrow:
          guard let onBack else { return .ignored }
          onBack()
          return .handled
        default:
          return .ignored
        }
      }
      .onKeyPress(keys: [.return]) { press in
        guard !hasField, !isEditing else { return .ignored }
        if KeyInput(press).isRepeat { return .handled }
        onActivate()
        return .handled
      }
      .onKeyPress(keys: [.tab]) { _ in .handled }
      .onKeyPress(.backtab) { .handled }
      .onKeyPress(.escape) {
        guard !isEditing else { return .ignored }
        onEscape()
        return .handled
      }
  }
}

struct HarnessPopoverRowBackground: ViewModifier {
  let isSelected: Bool
  let isEnabled: Bool

  func body(content: Content) -> some View {
    content
      .background(
        RoundedRectangle(cornerRadius: Theme.Layout.harnessPopoverRowRadius, style: .continuous)
          .fill(isSelected && isEnabled ? Color.theme.selectionFill : .clear)
      )
      .opacity(isEnabled ? 1 : Theme.Opacity.harnessPopoverRowDisabled)
      .contentShape(Rectangle())
  }
}

struct HarnessPopoverCheckSlot: View {
  let isChecked: Bool

  var body: some View {
    ZStack {
      if isChecked {
        MarkGlyph(
          kind: .success, width: Theme.Layout.harnessPopoverCheckGlyph,
          color: Color.theme.accentBright)
      }
    }
    .frame(width: Theme.Layout.harnessPopoverCheckWidth)
  }
}

enum HarnessPopoverStatus: Equatable {
  case failure(String)
  case submitting(String)
  case blocked(String)
}

struct HarnessPopoverStatusBand: View {
  let status: HarnessPopoverStatus

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.note) {
      switch status {
      case .failure:
        MarkGlyph(kind: .warning, width: 11, color: Color.theme.danger)
      case .submitting:
        StatusGlyphView(kind: .working, size: 10)
      case .blocked:
        MarkGlyph(kind: .warning, width: 11, color: Color.theme.stateWaiting)
      }
      Text(message)
        .font(Font.theme.harnessPopoverRowSub)
        .foregroundStyle(foreground)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, Theme.Layout.harnessPopoverSearchPadX)
    .padding(.vertical, Theme.Layout.harnessPopoverBandPadY)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
    }
  }

  private var message: String {
    switch status {
    case .failure(let text), .submitting(let text), .blocked(let text): text
    }
  }

  private var foreground: Color {
    switch status {
    case .failure: Color.theme.danger
    case .submitting: Color.theme.textMuted
    case .blocked: Color.theme.stateWaiting
    }
  }
}

extension View {
  func harnessPopoverKeyCapture(
    hasField: Bool,
    isEditing: Bool = false,
    onMove: @escaping (Int) -> Void,
    onJump: @escaping (Int) -> Void,
    onActivate: @escaping () -> Void,
    onForward: (() -> Void)? = nil,
    onBack: (() -> Void)? = nil,
    onEscape: @escaping () -> Void
  ) -> some View {
    modifier(
      HarnessPopoverKeyCapture(
        hasField: hasField, isEditing: isEditing, onMove: onMove, onJump: onJump,
        onActivate: onActivate, onForward: onForward, onBack: onBack, onEscape: onEscape))
  }

  func harnessPopoverRowBackground(isSelected: Bool, isEnabled: Bool = true) -> some View {
    modifier(HarnessPopoverRowBackground(isSelected: isSelected, isEnabled: isEnabled))
  }
}
