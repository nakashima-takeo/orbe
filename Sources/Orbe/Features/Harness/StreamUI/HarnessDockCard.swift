import AppKit
import SwiftUI

struct HarnessDockCard<Content: View>: View {
  let stream: HarnessStreamModel
  let isBottomRounded: Bool
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Layout.harnessInquiryCardGap) { content }
      .padding(.horizontal, Theme.Layout.harnessInquiryCardPadX)
      .padding(.top, Theme.Layout.harnessInquiryCardPadTop)
      .padding(.bottom, Theme.Layout.harnessInquiryCardPadBottom)
      .frame(maxWidth: .infinity, alignment: .leading)
      .clipShape(HarnessComposerCardTopShape(isRounded: true, isBottomRounded: isBottomRounded))
      .contentShape(Rectangle())
      .onTapGesture {
        if stream.focusCoordinator.activeFocus != .dockOther {
          stream.focusInquiryDock()
        }
      }
      .background {
        ZStack {
          HarnessInquiryFocusHost(
            focusCoordinator: stream.focusCoordinator,
            onWindow: { stream.handleDockFocusViewAttached() }
          )
          HarnessFocusRegionAnchor(region: .dock, focusCoordinator: stream.focusCoordinator)
        }
      }
  }
}

struct HarnessDockHeading: View {
  let title: String

  var body: some View {
    HStack(spacing: Theme.Space.note) {
      StatusGlyphView(kind: .waiting, size: Theme.Layout.harnessInquiryHeaderGlyphSize)
      Text(verbatim: title)
        .font(Font.theme.harnessInquiryHeader)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .truncationMode(.tail)
        .help(title)
    }
    .frame(minWidth: 0, alignment: .leading)
  }
}

struct HarnessDockErrorRow: View {
  let message: String

  var body: some View {
    HStack(alignment: .top, spacing: Theme.Space.note) {
      MarkGlyph(
        kind: .errorCircle,
        width: Theme.Layout.harnessLogGlyphSize,
        color: Color.theme.danger
      )
      .padding(.top, Theme.Space.hair)
      Text(verbatim: message)
        .font(Font.theme.harnessInquiryDescription)
        .foregroundStyle(Color.theme.danger)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct HarnessDockCommandText: View {
  let text: String

  private static let lineHeight: CGFloat = 1.48

  var body: some View {
    Text(verbatim: text)
      .font(Font.theme.harnessInquiryCommand)
      .lineSpacing(
        Theme.Typography.harnessInquiryCommand.extraLeading(lineHeight: Self.lineHeight)
      )
      .foregroundStyle(Color.theme.textPrimary)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
  }
}

struct HarnessDockButton: View {
  enum Role {
    case primary
    case secondary
    case reject
  }

  let title: String
  let role: Role
  let isKeyboardSelected: Bool
  let isDisabled: Bool
  let action: () -> Void

  private static let maxWidth: CGFloat = 240

  @State private var isPointerInside = false

  var body: some View {
    let style = style
    let ringOffset = Theme.Layout.harnessInquiryFocusRingOffset
    let ringStroke = Theme.Stroke.focusRing
    Button(action: action) {
      Text(verbatim: title)
        .font(style.isPrimary ? Font.theme.harnessButtonPrimary : Font.theme.harnessButton)
        .foregroundStyle(style.textColor)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, Theme.Layout.harnessInquiryButtonPadX)
        .frame(height: Theme.Layout.harnessInquiryButtonHeight)
        .frame(maxWidth: Self.maxWidth)
        .background(style.background)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
        .overlay {
          if !isDisabled, isKeyboardSelected {
            RoundedRectangle(
              cornerRadius: Theme.Layout.harnessButtonRadius + ringOffset + ringStroke
            )
            .strokeBorder(Color.theme.accentBright, lineWidth: ringStroke)
            .padding(-(ringOffset + ringStroke))
          }
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .help(title)
    .onHover { isPointerInside = $0 }
  }

  private struct Style {
    let isPrimary: Bool
    let textColor: Color
    let background: Color
  }

  private var style: Style {
    guard !isDisabled else {
      return Style(
        isPrimary: false, textColor: Color.theme.textMuted, background: Color.theme.bgSunken)
    }
    let isHovered = isPointerInside
    return switch role {
    case .primary:
      Style(
        isPrimary: true,
        textColor: Color.theme.onAccent,
        background: isHovered ? Color.theme.accentBright : Color.theme.accentPrimary
      )
    case .secondary:
      Style(
        isPrimary: false,
        textColor: Color.theme.textPrimary,
        background: Color.theme.surfaceInk.opacity(
          isHovered
            ? Theme.Opacity.harnessButtonSecondaryHover : Theme.Opacity.harnessButtonSecondary)
      )
    case .reject:
      Style(
        isPrimary: false,
        textColor: isHovered ? Color.theme.danger : Color.theme.textMuted,
        background: isHovered ? Color.theme.tintRed : .clear
      )
    }
  }
}

extension View {
  func harnessDockWell() -> some View {
    padding(.horizontal, Theme.Layout.harnessInquiryCmdPadX)
      .padding(.vertical, Theme.Layout.harnessInquiryCmdPadY)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.theme.harnessCodeBg)
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryCmdRadius))
  }
}

private struct HarnessInquiryFocusHost: NSViewRepresentable {
  let focusCoordinator: HarnessFocusCoordinator
  let onWindow: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(focusCoordinator: focusCoordinator) }

  func makeNSView(context: Context) -> HarnessInquiryFocusView {
    let view = HarnessInquiryFocusView(frame: .zero)
    view.onWindow = onWindow
    focusCoordinator.registerDockFocus(view)
    return view
  }

  func updateNSView(_ nsView: HarnessInquiryFocusView, context: Context) {
    nsView.onWindow = onWindow
    if context.coordinator.focusCoordinator !== focusCoordinator {
      context.coordinator.focusCoordinator?.unregisterDockFocus(nsView)
      context.coordinator.focusCoordinator = focusCoordinator
      focusCoordinator.registerDockFocus(nsView)
    }
  }

  static func dismantleNSView(_ nsView: HarnessInquiryFocusView, coordinator: Coordinator) {
    nsView.onWindow = nil
    coordinator.focusCoordinator?.unregisterDockFocus(nsView)
  }

  final class Coordinator {
    weak var focusCoordinator: HarnessFocusCoordinator?

    init(focusCoordinator: HarnessFocusCoordinator) {
      self.focusCoordinator = focusCoordinator
    }
  }
}

final class HarnessInquiryFocusView: NSView {
  var onWindow: (() -> Void)?

  override var acceptsFirstResponder: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      DispatchQueue.main.async { [weak self] in self?.onWindow?() }
    }
  }

  override func keyDown(with event: NSEvent) {}
}
