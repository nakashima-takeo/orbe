import AppKit
import SwiftUI

/// 確認・許可ドックの外枠（上端 1px 罫線・共通ヘッダ・発信元セッション表示・複数問い合わせ巡回・純粋フォーカサー）。
struct HarnessInquiryDockView: View {
  let model: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver
  @State private var isOpenHovered = false

  var body: some View {
    if case .stream = stream.screenMode, stream.isLive, let inquiry = model.activeInquiry {
      dockCard(for: inquiry)
        .padding(.horizontal, Theme.Layout.harnessStreamPadX)
        .frame(maxWidth: .infinity)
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
    return VStack(alignment: .leading, spacing: 0) {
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
    .padding(.top, Theme.Layout.harnessInquiryPadTop)
    .padding(.bottom, Theme.Layout.harnessInquiryPadBottom)
    .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth, alignment: .leading)
    .overlay(alignment: .top) {
      Rectangle()
        .fill(isFocused ? Color.theme.accentFocus : Color.theme.harnessLogGuide)
        .frame(height: isFocused ? Theme.Stroke.focusRing : Theme.Stroke.hairline)
    }
    .contentShape(Rectangle())
    .onTapGesture {
      if stream.focusCoordinator.activeFocus != .dockOther {
        stream.focusInquiryDock()
      }
    }
  }

  private func headerRow(for inquiry: HarnessInquiry) -> some View {
    let title = titleText(for: inquiry)
    return HStack(spacing: Theme.Space.step) {
      StatusGlyphView(kind: .waiting, size: Theme.Layout.harnessInquiryGlyphSize)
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
      sourceBadge(for: inquiry)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
      Spacer(minLength: Theme.Space.step)
      if model.inquiries.count > 1, let index = model.activeInquiryIndex {
        inquiryPager(currentIndex: index, total: model.inquiries.count)
      }
    }
    .padding(.bottom, Theme.Space.note)
  }

  @ViewBuilder
  private func sourceBadge(for inquiry: HarnessInquiry) -> some View {
    let label = sessionDisplayLabel(for: inquiry.sessionId)
    if inquiry.sessionId == stream.activeDisplayedSessionId {
      fontResolver.text(label, base: Theme.Typography.harnessMeta)
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
    } else {
      HStack(spacing: Theme.Space.note) {
        let key: L10nKey =
          inquiry.isPermission ? .harnessInquiryFromPermission : .harnessInquiryFromQuestion
        Text(localization.format(key, label))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.stateWaiting)
          .lineLimit(1)
        Button {
          stream.inspectSession(inquiry.sessionId)
        } label: {
          HStack(spacing: Theme.Space.hair) {
            Text(localization.string(.harnessActionOpenSession))
              .font(Font.theme.harnessLogAction)
            MarkGlyph(
              kind: .chevronRight,
              width: Theme.Layout.harnessLogChevronSize,
              color: isOpenHovered ? Color.theme.accentBright : Color.theme.accentPrimary
            )
          }
          .foregroundStyle(isOpenHovered ? Color.theme.accentBright : Color.theme.accentPrimary)
        }
        .buttonStyle(.plain)
        .onHover { isOpenHovered = $0 }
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
    .padding(.leading, Theme.Layout.harnessInquiryIndent)
    .padding(.top, Theme.Space.note)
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

  private func sessionDisplayLabel(for sessionId: String) -> String {
    guard let session = stream.sessions.first(where: { $0.id == sessionId }),
      let role = session.role, !role.isEmpty
    else { return sessionId }
    return "\(sessionId) \(role)"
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
