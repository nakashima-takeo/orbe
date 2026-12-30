import AppKit
import SwiftUI

final class MenuBarDropdown {
  var onSelectRow: (AttentionRow) -> Void = { _ in }
  var onSelectJobWait: (JobWaitRow) -> Void = { _ in }
  var onOpenOrbe: () -> Void = {}
  var onPermissionHint: () -> Void = {}
  var onQuitAll: () -> Void = {}
  var onClose: () -> Void = {}

  private let panel: DropdownPanel
  private var mouseMonitor: Any?
  private var closed = false

  init(
    store: AttentionStore, localization: LocalizationStore, permissionGranted: Bool,
    iconResolver: AgentIconResolver, fontResolver: ChromeFontResolver
  ) {
    panel = DropdownPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.level = .statusBar
    panel.isMovable = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.canHide = false

    let view = MenuBarDropdownView(
      store: store, localization: localization, permissionGranted: permissionGranted,
      iconResolver: iconResolver, fontResolver: fontResolver,
      onSelectRow: { [weak self] row in self?.onSelectRow(row) },
      onSelectJobWait: { [weak self] row in self?.onSelectJobWait(row) },
      onOpenOrbe: { [weak self] in self?.onOpenOrbe() },
      onPermissionHint: { [weak self] in self?.onPermissionHint() },
      onQuitAll: { [weak self] in self?.onQuitAll() })
    panel.contentView = NSHostingView(rootView: view)
    panel.onEscape = { [weak self] in self?.close() }
    panel.onCmdO = { [weak self] in self?.onOpenOrbe() }
    panel.onResignKey = { [weak self] in self?.close() }
  }

  func show(anchoredTo buttonFrame: NSRect, on screen: NSScreen?) {
    guard let content = panel.contentView else { return }
    content.layoutSubtreeIfNeeded()
    let size = content.fittingSize
    var x = buttonFrame.maxX - size.width
    var y = buttonFrame.minY - size.height - 4
    if let visible = screen?.visibleFrame {
      x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
      y = max(y, visible.minY + 8)
    }
    panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    panel.orderFrontRegardless()
    panel.makeKey()
    mouseMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown]
    ) { [weak self] _ in
      self?.close()
    }
  }

  func close() {
    guard !closed else { return }
    closed = true
    if let mouseMonitor {
      NSEvent.removeMonitor(mouseMonitor)
      self.mouseMonitor = nil
    }
    panel.orderOut(nil)
    onClose()
  }
}

private final class DropdownPanel: NSPanel {
  var onEscape: (() -> Void)?
  var onCmdO: (() -> Void)?
  var onResignKey: (() -> Void)?

  override var canBecomeKey: Bool { true }

  override func cancelOperation(_ sender: Any?) { onEscape?() }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
      event.charactersIgnoringModifiers == "o"
    {
      onCmdO?()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func resignKey() {
    super.resignKey()
    onResignKey?()
  }
}

struct MenuBarDropdownView: View {
  let store: AttentionStore
  let localization: LocalizationStore
  let permissionGranted: Bool
  var iconResolver = AgentIconResolver()
  var fontResolver = ChromeFontResolver()
  var onSelectRow: (AttentionRow) -> Void
  var onSelectJobWait: (JobWaitRow) -> Void
  var onOpenOrbe: () -> Void
  var onPermissionHint: () -> Void
  var onQuitAll: () -> Void

  @State private var hoveredRow: AnyHashable?

  private var panelFill: Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
          ? NSColor(srgbRed: 0x1e / 255, green: 0x1a / 255, blue: 0x26 / 255, alpha: 0.94)
          : NSColor(white: 1, alpha: 0.94)
      })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        if store.listRows.isEmpty, store.jobWaits.isEmpty {
          Text(localization.string(.attentionEmpty))
            .font(Font.theme.workspaceName)
            .foregroundStyle(Color.theme.textMuted)
            .padding(.vertical, 5)
            .padding(.horizontal, Theme.Space.step + Theme.Space.hair)
        } else {
          ForEach(store.listRows, id: \.tabId) { row in
            selectable(AttentionRowView(row: row), id: row.tabId) { onSelectRow(row) }
          }
          ForEach(store.jobWaits, id: \.notice.wait?.id) { row in
            selectable(JobWaitRowView(row: row), id: row.notice.wait?.id) { onSelectJobWait(row) }
          }
        }
        if let working = store.workingSummary {
          Rectangle()
            .fill(Color.theme.borderInk.opacity(0.08))
            .frame(height: Theme.Stroke.hairline)
            .padding(.vertical, 5)
            .padding(.horizontal, Theme.Space.step)
          HStack(spacing: Theme.Space.step) {
            StatusGlyphView(kind: .working, size: 12, symbol: iconResolver.symbol(for: .working))
            Text(
              localization.format(
                .menubarWorkingSummary, working.count, working.names.joined(separator: ", "))
            )
            .font(Font.theme.chrome)
            .foregroundStyle(Color.theme.textMuted)
            .lineLimit(1)
          }
          .padding(.vertical, Theme.Space.note)
          .padding(.horizontal, Theme.Space.step + Theme.Space.hair)
          .opacity(0.6)
        }
      }
      .padding(Theme.Space.note)

      Rectangle().fill(Color.theme.borderInk.opacity(0.08)).frame(height: Theme.Stroke.hairline)
      HStack(spacing: 0) {
        Text(localization.string(.menubarClickToTab))
          .foregroundStyle(Color.theme.textMuted)
        Spacer(minLength: Theme.Space.beat)
        HStack(spacing: Theme.Space.tick) {
          Text(localization.string(.menubarOpenOrbe))
            .foregroundStyle(Color.theme.textSecondary)
          Text("⌘O")
            .foregroundStyle(Color.theme.textMuted)
        }
        .contentShape(Rectangle())
        .onTapGesture { onOpenOrbe() }
      }
      .font(Font.theme.meta)
      .padding(.vertical, Theme.Space.step)
      .padding(.horizontal, Theme.Space.bar)

      if !permissionGranted {
        Text(localization.string(.menubarPermissionHint))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .padding(.horizontal, Theme.Space.bar)
          .padding(.bottom, Theme.Space.step)
          .contentShape(Rectangle())
          .onTapGesture { onPermissionHint() }
      }

      Rectangle().fill(Color.theme.borderInk.opacity(0.08)).frame(height: Theme.Stroke.hairline)
      Text(localization.string(.menuQuitAll))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textSecondary)
        .padding(.vertical, Theme.Space.step)
        .padding(.horizontal, Theme.Space.bar)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { onQuitAll() }
    }
    .frame(width: 420, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 14).fill(panelFill))
    .overlay(
      RoundedRectangle(cornerRadius: 14)
        .strokeBorder(Color.theme.borderInk.opacity(0.08), lineWidth: Theme.Stroke.hairline)
    )
    .environment(\.localization, localization)
    .environment(\.agentIconResolver, iconResolver)
    .environment(\.chromeFontResolver, fontResolver)
  }

  private func selectable(
    _ row: some View, id: AnyHashable, onSelect: @escaping () -> Void
  ) -> some View {
    row
      .padding(.vertical, 5)
      .padding(.horizontal, Theme.Space.step + Theme.Space.hair)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.row)
          .fill(hoveredRow == id ? Color.theme.selectionFill : .clear)
      )
      .contentShape(Rectangle())
      .onTapGesture(perform: onSelect)
      .onHover { if $0 { hoveredRow = id } }
  }
}

private struct JobWaitRowView: View {
  let row: JobWaitRow

  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      MarkGlyph(kind: .job, width: 12, color: row.notice.event.color)
      fontResolver.text(row.workspaceName, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .layoutPriority(1)
      Text("›")
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
      fontResolver.text(row.notice.name, base: Theme.Typography.chrome)
        .font(Font.theme.chrome)
        .foregroundStyle(Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: Theme.Space.step)
      Text(l10n.string(.menubarJobWaiting))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
    }
    .padding(.vertical, Theme.Space.hair)
  }
}
