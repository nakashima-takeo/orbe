import AppKit
import SwiftUI

/// 浮遊コンポーザーカード上段へ変形して入る確認カード（上端 2px 待ち色ライン・発生元リンク・裏稼働 1 リンク・
/// 複数問い合わせページャ・純粋フォーカサー）。カードの外枠・背景はコンポーザーカードが持つ。
struct HarnessInquiryDockView: View {
  let model: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @State private var isSourceHovered = false

  var body: some View {
    if case .stream = stream.screenMode, stream.isLive, let inquiry = model.activeInquiry {
      dockCard(for: inquiry)
        .background {
          ZStack {
            HarnessInquiryFocusHost(
              focusCoordinator: stream.focusCoordinator,
              onWindow: { stream.handleDockFocusViewAttached() }
            )
            HarnessFocusRegionAnchor(region: .dock, focusCoordinator: stream.focusCoordinator)
          }
        }
        .onChange(of: stream.inquiryFocusRequest, initial: true) { _, _ in
          stream.handleDockFocusViewAttached()
        }
    }
  }

  private func dockCard(for inquiry: HarnessInquiry) -> some View {
    let isFocused = stream.focusCoordinator.isDockFocused
    return VStack(alignment: .leading, spacing: Theme.Layout.harnessInquiryCardGap) {
      headerRow(for: inquiry)
      switch inquiry.kind {
      case .question(let questions):
        HarnessInquiryQuestionView(
          inquiryId: inquiry.id,
          questions: questions,
          model: model,
          stream: stream
        )
        .id(inquiry.id)
      case .permission(let permission):
        HarnessInquiryPermissionView(
          inquiryId: inquiry.id,
          permission: permission,
          model: model,
          stream: stream
        )
        .id(inquiry.id)
      }
      if let error = model.errorMessage, !error.isEmpty {
        errorRow(error)
      }
    }
    .padding(.horizontal, Theme.Layout.harnessInquiryCardPadX)
    .padding(.top, Theme.Layout.harnessInquiryCardPadTop)
    .padding(.bottom, Theme.Layout.harnessInquiryCardPadBottom)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) {
      Rectangle()
        .fill(
          Color.theme.stateWaiting.opacity(
            isFocused ? 1 : Theme.Opacity.harnessWaitingAccentUnfocused)
        )
        .frame(height: Theme.Layout.harnessComposerTopAccentHeight)
    }
    .clipShape(HarnessComposerCardTopShape())
    .contentShape(Rectangle())
    .onTapGesture {
      if stream.focusCoordinator.activeFocus != .dockOther {
        stream.focusInquiryDock()
      }
    }
  }

  private func headerRow(for inquiry: HarnessInquiry) -> some View {
    let title = titleText(for: inquiry)
    return HStack(spacing: Theme.Space.note) {
      StatusGlyphView(kind: .waiting, size: Theme.Layout.harnessInquiryHeaderGlyphSize)
      Text(verbatim: title)
        .font(Font.theme.harnessInquiryHeader)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .truncationMode(.tail)
        .help(title)
      if let kindTag = permissionKindTag(for: inquiry) {
        Text(verbatim: kindTag)
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
          .truncationMode(.tail)
          .padding(.horizontal, Theme.Space.note)
          .padding(.vertical, 1)
          .background(Color.theme.bgSunken)
          .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
      }
      sourceView(for: inquiry)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
      Spacer(minLength: Theme.Space.step)
      HarnessInquiryBackgroundWorkLink(stream: stream)
        .layoutPriority(1)
      if model.inquiries.count > 1, let index = model.activeInquiryIndex {
        inquiryPager(currentIndex: index, total: model.inquiries.count)
      }
    }
  }

  @ViewBuilder
  private func sourceView(for inquiry: HarnessInquiry) -> some View {
    let name = sourceName(for: inquiry.sessionId)
    HStack(spacing: Theme.Space.note) {
      Text(verbatim: "·")
        .font(Font.theme.harnessInquirySource)
        .foregroundStyle(Color.theme.harnessLogGuide)
      if inquiry.sessionId == stream.activeDisplayedSessionId {
        Text(verbatim: name)
          .font(Font.theme.harnessInquirySource)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
      } else {
        Button {
          stream.inspectSession(inquiry.sessionId)
        } label: {
          HStack(spacing: Theme.Space.hair) {
            Text(verbatim: name)
              .font(Font.theme.harnessInquirySource)
              .lineLimit(1)
            MarkGlyph(
              kind: .chevronRight,
              width: Theme.Layout.harnessComposerToolbarChevronSize,
              color: isSourceHovered ? Color.theme.textPrimary : Color.theme.textMuted
            )
          }
          .foregroundStyle(isSourceHovered ? Color.theme.textPrimary : Color.theme.textMuted)
          .padding(.horizontal, Theme.Layout.harnessInquirySourcePadX)
          .padding(.vertical, 1)
          .background(
            Color.theme.surfaceInk.opacity(isSourceHovered ? Theme.Opacity.harnessGhostHover : 0)
          )
          .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(localization.format(.harnessInquiryOpenSourceHelp, name))
        .onHover { isSourceHovered = $0 }
      }
    }
  }

  private func inquiryPager(currentIndex: Int, total: Int) -> some View {
    HStack(spacing: Theme.Space.tick) {
      Button {
        model.cycleInquiry(delta: -1)
        stream.focusInquiryDock()
      } label: {
        MarkGlyph(
          kind: .chevronLeft,
          width: Theme.Layout.harnessLogChevronSize,
          color: Color.theme.textMuted
        )
        .padding(Theme.Space.hair)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(localization.string(.harnessInquiryPreviousLabel))

      Text(localization.format(.harnessInquiryCounter, currentIndex + 1, total))
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.textSecondary)

      Button {
        model.cycleInquiry(delta: 1)
        stream.focusInquiryDock()
      } label: {
        MarkGlyph(
          kind: .chevronRight,
          width: Theme.Layout.harnessLogChevronSize,
          color: Color.theme.textMuted
        )
        .padding(Theme.Space.hair)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(localization.string(.harnessInquiryNextLabel))

      Text(verbatim: "· Tab")
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
    }
    .fixedSize()
  }

  private func errorRow(_ message: String) -> some View {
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

  private func titleText(for inquiry: HarnessInquiry) -> String {
    switch inquiry.kind {
    case .question(let questions):
      let draft = model.questionDraft(for: inquiry.id, count: questions.count)
      if questions.indices.contains(draft.currentQuestionIndex) {
        let header = HarnessTextSanitizer.sanitizeTitle(
          questions[draft.currentQuestionIndex].header)
        if !header.isEmpty { return header }
      }
      return localization.string(.harnessInquiryDefaultTitle)
    case .permission(let permission):
      return HarnessTextSanitizer.sanitizeApprovalSingleLine(
        permission.title, limit: HarnessTextSanitizer.maxToolTitleLimit)
    }
  }

  private func permissionKindTag(for inquiry: HarnessInquiry) -> String? {
    guard case .permission(let permission) = inquiry.kind else { return nil }
    return HarnessTextSanitizer.sanitizeOptionalApprovalSingleLine(permission.kind)
  }

  private func sourceName(for sessionId: String) -> String {
    let session = stream.sessions.first { $0.id == sessionId }
    return HarnessSessionPresentation.shortName(
      id: sessionId,
      isRoot: session.map { $0.parentId == nil } ?? (sessionId == stream.rootSessionId),
      role: session?.role,
      localization: localization
    )
  }
}

/// 確認カードのヘッダ右端の裏稼働 1 リンク。高頻度に変わる `liveActivity` はこの末端だけが購読する。
/// 表示中以外の稼働セッションがあれば先頭へ移るリンク、表示中セッション自身だけなら移動しない静かな稼働表示。
struct HarnessInquiryBackgroundWorkLink: View {
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    let chips = stream.liveActivity.backgroundWorkingSessions
    let others = chips.filter { $0.id != stream.activeDisplayedSessionId }
    if let target = others.first ?? chips.first {
      let label = linkLabel(target: target, extraCount: max(0, others.count - 1))
      if others.isEmpty {
        content(label: label, color: Color.theme.harnessTextSubtle)
      } else {
        Button {
          stream.inspectSession(target.isRoot ? nil : target.id)
        } label: {
          content(
            label: label,
            color: isHovered ? Color.theme.textPrimary : Color.theme.textMuted
          )
          .background(
            Color.theme.surfaceInk.opacity(isHovered ? Theme.Opacity.harnessGhostHover : 0)
          )
          .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessLiveChipRadius))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
      }
    }
  }

  private func content(label: String, color: Color) -> some View {
    HStack(spacing: Theme.Space.tick) {
      StatusGlyphView(kind: .working, size: Theme.Layout.harnessLiveChipGlyphSize)
      Text(verbatim: label)
        .font(Font.theme.harnessInquirySource)
        .foregroundStyle(color)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .padding(.horizontal, Theme.Layout.harnessInquirySourcePadX)
    .padding(.vertical, Theme.Space.hair)
  }

  private func linkLabel(target: HarnessLiveSessionChip, extraCount: Int) -> String {
    let name = HarnessSessionPresentation.shortName(
      id: target.id, isRoot: target.isRoot, role: target.role, localization: localization)
    return extraCount > 0
      ? localization.format(.harnessInquiryBackgroundWorkingMore, name, extraCount)
      : localization.format(.harnessInquiryBackgroundWorking, name)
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

/// 確認カードの非テキスト操作域に配置する純粋フォーカサー。
/// キー裁定は主窓 `OrbeWindow.sendEvent` 単一関門に集約するため自身ではキー処理を行わない。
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
