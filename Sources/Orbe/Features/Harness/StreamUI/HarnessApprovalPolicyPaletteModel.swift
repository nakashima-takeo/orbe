import SwiftUI

/// ハーネス会話の承認ポリシー切替パレット（検索欄なし固定 3 行・`PaletteOverlay` / `PaletteCard` 基盤）。
@MainActor
@Observable
final class HarnessApprovalPolicyPaletteModel {
  struct Snapshot: Equatable {
    let kind: HarnessAgentKind
    let currentPolicy: HarnessApprovalPolicy
    let blocker: HarnessApprovalPolicySwitchBlocker?
    let hasRunningNextTurnApprovalSession: Bool

    init(
      kind: HarnessAgentKind,
      currentPolicy: HarnessApprovalPolicy,
      blocker: HarnessApprovalPolicySwitchBlocker?,
      hasRunningNextTurnApprovalSession: Bool = false
    ) {
      self.kind = kind
      self.currentPolicy = currentPolicy
      self.blocker = blocker
      self.hasRunningNextTurnApprovalSession = hasRunningNextTurnApprovalSession
    }
  }

  private enum RowEntry {
    case failure
    case notice
    case policy(HarnessApprovalPolicy)

    var policy: HarnessApprovalPolicy? {
      if case .policy(let policy) = self { return policy }
      return nil
    }
  }

  private enum RebuildMode {
    case initial
    case preserveAnchor
  }

  let workspaceId: UUID
  let tabId: Int
  let render = PaletteModel()

  var onSubmitPolicy: ((HarnessApprovalPolicy) async -> HarnessSetApprovalPolicyResult)?
  var onDismiss: (() -> Void)?

  private let localization: LocalizationStore
  private var snapshot: Snapshot
  private var isSubmitting = false
  private(set) var lastError: String?
  private var rowEntries: [RowEntry] = []

  init(
    workspaceId: UUID,
    tabId: Int,
    snapshot: Snapshot,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) {
    self.workspaceId = workspaceId
    self.tabId = tabId
    self.snapshot = snapshot
    self.localization = localization

    render.breadcrumb =
      "\(localization.string(.harnessApprovalPaletteBreadcrumb)) · \(snapshot.kind.rawValue)"
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.surface = .popup
    render.scrimStrength = .normal
    render.hintKeys = [
      PaletteModel.HintKey(key: "↵", label: localization.string(.harnessModelPaletteHintSwitch)),
      PaletteModel.HintKey(key: "↑↓", label: localization.string(.harnessModelPaletteHintSelect)),
      PaletteModel.HintKey(key: "esc", label: localization.string(.harnessModelPaletteHintClose)),
    ]

    render.onScrimTap = { [weak self] in self?.onDismiss?() }
    render.onTapRow = { [weak self] index in
      guard let self, self.render.rows.indices.contains(index), self.render.rows[index].enabled
      else { return }
      self.render.selected = index
      self.activate()
    }
    render.onUp = { [weak self] in self?.render.move(-1) }
    render.onDown = { [weak self] in self?.render.move(1) }
    render.onJumpTop = { [weak self] in self?.render.jump(-1) }
    render.onJumpBottom = { [weak self] in self?.render.jump(1) }
    render.onActivate = { [weak self] in self?.activate() }
    render.onEscape = { [weak self] in self?.onDismiss?() }

    rebuild(mode: .initial)
  }

  func focus() { render.focus() }

  func update(snapshot next: Snapshot) {
    guard snapshot != next else { return }
    snapshot = next
    render.breadcrumb =
      "\(localization.string(.harnessApprovalPaletteBreadcrumb)) · \(next.kind.rawValue)"
    rebuild(mode: .preserveAnchor)
  }

  func setError(_ message: String?) {
    if let message, !message.isEmpty {
      lastError = HarnessTextSanitizer.sanitizeErrorMessage(
        message, fallback: localization.string(.harnessApprovalPaletteErrorFallback))
    } else {
      lastError = nil
    }
    rebuild(mode: .preserveAnchor)
  }

  func activate() {
    guard !isSubmitting, snapshot.blocker == nil else { return }
    guard rowEntries.indices.contains(render.selected),
      let target = rowEntries[render.selected].policy
    else { return }
    if target == snapshot.currentPolicy {
      onDismiss?()
      return
    }
    guard let submit = onSubmitPolicy else { return }
    isSubmitting = true
    lastError = nil
    rebuild(mode: .preserveAnchor)
    Task { @MainActor [weak self] in
      let result = await submit(target)
      guard let self else { return }
      self.isSubmitting = false
      switch result {
      case .switched:
        self.onDismiss?()
      case .rejected(let reason):
        self.lastError = HarnessTextSanitizer.sanitizeErrorMessage(
          reason, fallback: self.localization.string(.harnessApprovalPaletteErrorFallback))
        self.rebuild(mode: .preserveAnchor)
      }
    }
  }

  private func rebuild(mode: RebuildMode) {
    let anchorPolicy = mode == .preserveAnchor ? currentSelectedPolicy : nil
    let effectiveBlocker: HarnessApprovalPolicySwitchBlocker? =
      isSubmitting ? .switching : snapshot.blocker
    render.caption = effectiveBlocker.map(blockerCaption(for:)) ?? ""

    var rows: [PaletteModel.RowItem] = []
    var entries: [RowEntry] = []
    if let err = lastError, !err.isEmpty {
      rows.append(.init(label: err, chevron: false, enabled: false, failure: true))
      entries.append(.failure)
    }

    let enabled = effectiveBlocker == nil
    for policy in HarnessApprovalPolicy.allCases {
      let isCurrent = policy == snapshot.currentPolicy
      let labelText = localization.string(policy.labelKey)
      let detailText = localization.string(policy.descriptionKey)
      let prefix = isCurrent ? "● " : "  "
      rows.append(
        PaletteModel.RowItem(
          label: prefix + labelText,
          chevron: false,
          enabled: enabled,
          dimmed: !enabled,
          detail: detailText,
          customContent: AnyView(
            HarnessApprovalPolicyPaletteRowView(
              policy: policy,
              isCurrent: isCurrent,
              label: labelText,
              detail: detailText
            )
          )
        )
      )
      entries.append(.policy(policy))
    }

    if snapshot.hasRunningNextTurnApprovalSession {
      let noticeText = localization.string(.harnessApprovalPaletteNextTurnNotice)
      rows.append(
        PaletteModel.RowItem(
          label: noticeText,
          chevron: false,
          enabled: false,
          customContent: AnyView(HarnessApprovalPolicyNextTurnNoticeRow(text: noticeText))
        )
      )
      entries.append(.notice)
    }

    rowEntries = entries
    render.rows = rows
    placeSelection(mode: mode, anchorPolicy: anchorPolicy)
  }

  private func placeSelection(mode: RebuildMode, anchorPolicy: HarnessApprovalPolicy?) {
    switch mode {
    case .initial:
      if let idx = rowEntries.firstIndex(where: { $0.policy == snapshot.currentPolicy }) {
        render.place(idx)
        return
      }
      render.place(firstPolicyRowIndex ?? 0)
    case .preserveAnchor:
      if let anchorPolicy, let idx = rowEntries.firstIndex(where: { $0.policy == anchorPolicy }) {
        render.restoreSelection(idx)
        return
      }
      if let firstEnabled = render.rows.firstIndex(where: \.enabled) {
        render.place(firstEnabled)
      } else if let firstPolicy = firstPolicyRowIndex {
        render.place(firstPolicy)
      } else {
        render.clampSelection()
      }
    }
  }

  private var firstPolicyRowIndex: Int? {
    rowEntries.firstIndex { $0.policy != nil }
  }

  private var currentSelectedPolicy: HarnessApprovalPolicy? {
    guard rowEntries.indices.contains(render.selected) else { return nil }
    return rowEntries[render.selected].policy
  }

  private func blockerCaption(for blocker: HarnessApprovalPolicySwitchBlocker) -> String {
    switch blocker {
    case .closing: localization.string(.harnessApprovalBlockerClosing)
    case .switching: localization.string(.harnessApprovalBlockerSwitching)
    case .modelSwitching: localization.string(.harnessApprovalBlockerModelSwitching)
    case .notReady: localization.string(.harnessApprovalBlockerNotReady)
    }
  }
}

/// 承認ポリシーパレットの次ターン反映案内行（`codex` / `agy` 進行中ターン存在時）。
private struct HarnessApprovalPolicyNextTurnNoticeRow: View {
  let text: String

  var body: some View {
    HStack(alignment: .center, spacing: Theme.Space.note) {
      MarkGlyph(
        kind: .warning,
        width: Theme.Layout.harnessInquiryGlyphSize,
        color: Color.theme.stateWaiting
      )
      Text(verbatim: text)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Theme.Space.step)
    .padding(.vertical, Theme.Space.note)
    .background(Color.theme.harnessBannerWarningBg)
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.sm)
        .stroke(Color.theme.stateWaiting.opacity(0.35), lineWidth: Theme.Stroke.hairline)
    )
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm))
  }
}

/// 承認ポリシーパレットの 1 行カスタムビュー（`●` 揃え・`確認なし` の警告グリフと注意色・補足説明）。
private struct HarnessApprovalPolicyPaletteRowView: View {
  let policy: HarnessApprovalPolicy
  let isCurrent: Bool
  let label: String
  let detail: String

  @Environment(\.paletteRowSelected) private var isSelected

  private var labelColor: Color {
    if policy == .never { return Color.theme.danger }
    return isSelected ? Color.theme.textPrimary : Color.theme.textSecondary
  }

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      HStack(spacing: Theme.Space.note) {
        Text(verbatim: isCurrent ? "●" : " ")
          .font(Font.theme.workspaceName)
          .foregroundStyle(labelColor)
          .frame(width: 12, alignment: .center)
        HStack(spacing: Theme.Space.tick) {
          if policy == .never {
            MarkGlyph(
              kind: .warning,
              width: Theme.Layout.harnessInquiryGlyphSize,
              color: Color.theme.danger
            )
          }
          Text(verbatim: label)
            .font(Font.theme.workspaceName)
            .foregroundStyle(labelColor)
            .lineLimit(1)
        }
      }
      .layoutPriority(1)
      Text(verbatim: detail)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
    }
  }
}
