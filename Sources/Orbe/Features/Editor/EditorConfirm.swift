import AppKit
import SwiftUI

struct EditorConfirmContent: Equatable {
  let title: String
  let message: String
  let confirmTitle: String
  let label: String
}

@MainActor @Observable
final class EditorConfirm {
  private(set) var content: EditorConfirmContent?
  @ObservationIgnored private var action: (() -> Void)?
  @ObservationIgnored var onShow: () -> Void = {}
  @ObservationIgnored var onClose: (EditorDismissal) -> Void = { _ in }

  var isShown: Bool { content != nil }

  func show(_ content: EditorConfirmContent, confirm action: @escaping () -> Void) {
    guard !isShown else { return }
    self.content = content
    self.action = action
    onShow()
  }

  func close(_ dismissal: EditorDismissal) {
    guard isShown else { return }
    content = nil
    action = nil
    onClose(dismissal)
  }

  func confirm() {
    guard isShown, let action else { return }
    close(.owner)
    action()
  }
}

final class EditorConfirmHost: NSView {
  let confirm: EditorConfirm
  private let hosting: EditorConfirmHosting
  private var pressMonitor: Any?

  init(confirm: EditorConfirm, root: EditorConfirmRoot) {
    self.confirm = confirm
    hosting = EditorConfirmHosting(rootView: root)
    super.init(frame: .zero)
    addSubview(hosting)
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  deinit {
    MainActor.assumeIsolated { didClose() }
  }

  func didShow() {
    guard pressMonitor == nil else { return }
    let filter: (NSEvent) -> NSEvent? = { [weak self] event in
      MainActor.assumeIsolated { self?.drops(event) == true ? nil : event }
    }
    pressMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: filter)
  }

  func didClose() {
    if let pressMonitor { NSEvent.removeMonitor(pressMonitor) }
    pressMonitor = nil
  }

  private func drops(_ event: NSEvent) -> Bool {
    guard let window, event.window === window, event.clickCount > 1,
      let hit = window.contentView?.hitTest(event.locationInWindow)
    else { return false }
    return hit === self || hit.isDescendant(of: self)
  }

  var root: EditorConfirmRoot {
    get { hosting.rootView }
    set { hosting.rootView = newValue }
  }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  override func layout() {
    super.layout()
    hosting.frame = bounds
  }

  override func keyDown(with event: NSEvent) {
    if event.charactersIgnoringModifiers == "\u{1b}" { confirm.close(.escape) }
  }

  override func mouseDown(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}

  override func isAccessibilityElement() -> Bool { confirm.isShown }
  override func accessibilityRole() -> NSAccessibility.Role? { .group }
  override func accessibilitySubrole() -> NSAccessibility.Subrole? { .dialog }
  override func accessibilityRoleDescription() -> String? {
    NSAccessibility.Role.window.description(with: .dialog)
  }
  override func accessibilityLabel() -> String? { confirm.content?.label }
  override func isAccessibilityModal() -> Bool { true }
}

private final class EditorConfirmHosting: NSHostingView<EditorConfirmRoot> {
  override var acceptsFirstResponder: Bool { false }
}

struct EditorConfirmRoot: View {
  let confirm: EditorConfirm
  let localization: LocalizationStore
  let translucency: ChromeTranslucency

  var body: some View {
    ZStack(alignment: .top) {
      if let content = confirm.content {
        Color.theme.editorConfirmVeil
        EditorConfirmDialog(
          content: content, cancel: { confirm.close(.owner) }, confirm: confirm.confirm
        )
        .frame(maxWidth: Theme.Layout.editorConfirmWidth)
        .padding(.horizontal, Theme.Layout.editorConfirmInset)
        .padding(.top, Theme.Layout.editorConfirmTop)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .environment(\.localization, localization)
    .environment(\.chromeTranslucency, translucency)
  }
}

struct EditorConfirmDialog: View {
  let content: EditorConfirmContent
  let cancel: () -> Void
  let confirm: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    GlassPanel(level: .popup, cornerRadius: Theme.Layout.editorConfirmRadius) {
      VStack(alignment: .leading, spacing: 0) {
        EditorConfirmText(
          text: content.title, font: Theme.Typography.editorConfirmTitle,
          lineHeight: Theme.Typography.editorConfirmTitleLineHeight, color: Color.theme.textPrimary)
        EditorConfirmText(
          text: content.message, font: Theme.Typography.editorConfirmMessage,
          lineHeight: Theme.Typography.editorConfirmMessageLineHeight,
          color: Color.theme.textSecondary
        )
        .padding(.top, Theme.Layout.editorConfirmMessageGap)
        HStack(spacing: Theme.Layout.editorConfirmButtonGap) {
          Spacer(minLength: 0)
          EditorLargeButton(
            title: l10n.string(.commonCancel), key: .text("esc"), ground: .neutral, action: cancel)
          EditorLargeButton(title: content.confirmTitle, ground: .danger, action: confirm)
        }
        .padding(.top, Theme.Layout.editorConfirmButtonsGap)
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.top, Theme.Layout.editorConfirmPadTop)
      .padding(.horizontal, Theme.Layout.editorConfirmPadX)
      .padding(.bottom, Theme.Layout.editorConfirmPadBottom)
    }
  }
}

private struct EditorConfirmText: View {
  let text: String
  let font: NSFont
  let lineHeight: CGFloat
  let color: Color

  var body: some View {
    let extra = font.extraLeading(lineHeight: lineHeight)
    Text(text)
      .font(Font(font as CTFont))
      .lineSpacing(extra)
      .foregroundStyle(color)
      .padding(.vertical, extra / 2)
  }
}
