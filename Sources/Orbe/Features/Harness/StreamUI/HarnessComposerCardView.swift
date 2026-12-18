import SwiftUI

/// ハーネス画面下部の浮遊コンポーザーカード（単一カラム 740px・角丸 14）。
/// 上段（確認カード／ライブキャップ）・予約入力行・入力欄（直上に `/` 補完）・下部ツールバーを 1 枚の器に収める。
/// 外枠の面・枠・影は背景とオーバーレイで描き、カード全体はクリップしない。`/` 補完は入力欄の位置を
/// アンカーで受け取り、外枠より手前の層で入力欄の直上へ重ねる（上段や外枠の線に隠されない）。
/// ライブ進捗の詳細は購読せず、外枠と上段の切替は粗い真偽（`showsLiveStrip`・`hasActiveInquiry`）だけで決める。
/// カードの直下には常時 Usage フッター帯を置く（コンテキスト使用量と使用量の購読は帯の末端に閉じる）。
struct HarnessComposerCardView: View {
  let composer: HarnessComposerModel
  let inquiryDock: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization

  private enum ShellTone {
    case idle
    case focused
    case running
    case waiting
  }

  private static let composerMetrics = MessageTextView.Metrics(
    font: Theme.Typography.harnessComposerInput,
    height: Theme.Layout.harnessComposerInputLineHeight,
    lineHeight: Theme.Layout.harnessComposerInputLineHeight,
    leading: 0,
    trailing: 0
  )

  var body: some View {
    let hasFooter = stream.usageStore != nil
    VStack(spacing: Theme.Layout.harnessUsageFooterTopGap) {
      card
        .harnessPopoverAnchor(.card, in: stream.popoverAnchorHost)
      if hasFooter {
        HarnessUsageFooterStrip(
          target: stream.usageTarget, isOpen: stream.activePopoverKind == .usage,
          onTap: { stream.openUsagePopover() }
        )
        .harnessPopoverAnchor(.usageFooter, in: stream.popoverAnchorHost)
        .padding(.horizontal, Theme.Layout.harnessUsageFooterInset)
      }
    }
    .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth)
    .padding(.horizontal, Theme.Layout.harnessStreamPadX)
    .padding(.top, Theme.Layout.harnessComposerOuterPadTop)
    .padding(
      .bottom,
      hasFooter
        ? Theme.Layout.harnessComposerOuterPadBottomWithFooter
        : Theme.Layout.harnessComposerOuterPadBottom
    )
    .frame(maxWidth: .infinity)
  }

  private var card: some View {
    let tone = shellTone
    return VStack(alignment: .leading, spacing: 0) {
      topSection
      if stream.isLive, !stream.queuedHumanInputs.isEmpty {
        HarnessComposerQueuedRow(
          inputs: stream.queuedHumanInputs,
          isTopEdge: !stream.hasActiveInquiry && !stream.showsLiveStrip
        )
      }
      if stream.showsComposerInput {
        inputSection
      }
      HarnessComposerToolbar(composer: composer, stream: stream)
    }
    .padding(Theme.Stroke.hairline)
    .background { shellBackground(tone) }
    .overlay { shellBorder(tone).allowsHitTesting(false) }
    .overlayPreferenceValue(HarnessComposerInputAnchorKey.self) { anchor in
      if let anchor {
        slashPopupLayer(above: anchor)
      }
    }
  }

  private var shellTone: ShellTone {
    if stream.hasActiveInquiry { return .waiting }
    if stream.showsLiveStrip { return .running }
    if stream.focusCoordinator.activeFocus == .composer { return .focused }
    return .idle
  }

  @ViewBuilder
  private var topSection: some View {
    if stream.hasActiveInquiry {
      HarnessInquiryDockView(model: inquiryDock, stream: stream)
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
    } else if stream.showsLiveStrip {
      HarnessComposerLiveCapView(stream: stream)
    }
  }

  private var inputSection: some View {
    HarnessComposerTextField(
      text: composer.draft,
      programmaticSerial: composer.programmaticTextSerial,
      discardUndo: composer.programmaticDiscardUndo,
      placeholder: localization.string(placeholderKey),
      isEditable: stream.isLive,
      maxLines: 6,
      metrics: Self.composerMetrics,
      focusCoordinator: stream.focusCoordinator,
      focusSlot: .composer,
      onWindowAttached: { _ in stream.handleComposerTextViewAttached() },
      onUserTextChange: { composer.updateDraftFromUser($0) },
      onCompositionChange: { composer.setComposing($0) },
      onCommit: { stream.handleComposerCommit() },
      onKeyCommand: { command in stream.handleComposerMoveCommand(command) }
    )
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.top, Theme.Layout.harnessComposerInputPadTop)
    .padding(.horizontal, Theme.Layout.harnessComposerInputPadX)
    .padding(.bottom, Theme.Layout.harnessComposerInputPadBottom)
    .anchorPreference(key: HarnessComposerInputAnchorKey.self, value: .bounds) { bounds in
      showsSlashPopup ? bounds : nil
    }
  }

  /// 入力欄の上端へ下端をそろえた `/` 補完。高さが足りなければカードの上へはみ出して伸びる。
  private func slashPopupLayer(above anchor: Anchor<CGRect>) -> some View {
    GeometryReader { proxy in
      let input = proxy[anchor]
      HarnessSlashPopupView(model: composer)
        .padding(.bottom, Theme.Space.note)
        .frame(width: input.width, height: max(0, input.minY), alignment: .bottom)
        .offset(x: input.minX)
    }
  }

  private var placeholderKey: L10nKey {
    if !stream.isLive { return .harnessComposerPlaceholderOffline }
    if stream.hasRunningTurn || stream.hasActiveInquiry { return .harnessComposerPlaceholderQueued }
    return .harnessComposerPlaceholderLive
  }

  private var showsSlashPopup: Bool {
    stream.isLive && composer.isSlashPopupOpen && stream.focusCoordinator.activeFocus == .composer
  }

  private func shellBackground(_ tone: ShellTone) -> some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerCardRadius)
    return
      shape
      .fill(
        Color.theme.harnessComposerBg.shadow(
          .inner(color: Color.theme.harnessComposerInnerShimmer, radius: 0, x: 0, y: 1))
      )
      .shadow(
        color: haloColor(tone),
        radius: Theme.Layout.harnessComposerHaloRadius
      )
      .shadow(
        color: Color.theme.harnessComposerShadow,
        radius: Theme.Layout.harnessComposerShadowRadius,
        x: 0,
        y: Theme.Layout.harnessComposerShadowY
      )
  }

  @ViewBuilder
  private func shellBorder(_ tone: ShellTone) -> some View {
    let radius = Theme.Layout.harnessComposerCardRadius
    ZStack {
      if tone == .focused {
        let halo = Theme.Layout.harnessComposerFocusHaloWidth
        RoundedRectangle(cornerRadius: radius + halo)
          .strokeBorder(Color.theme.harnessComposerFocusHalo, lineWidth: halo)
          .padding(-halo)
      }
      RoundedRectangle(cornerRadius: radius)
        .strokeBorder(borderColor(tone), lineWidth: Theme.Stroke.hairline)
    }
  }

  private func borderColor(_ tone: ShellTone) -> Color {
    switch tone {
    case .idle: Color.theme.harnessComposerBorder
    case .focused: Color.theme.harnessComposerBorderFocus
    case .running: Color.theme.harnessComposerLiveBorder
    case .waiting: Color.theme.harnessComposerWaitingBorder
    }
  }

  private func haloColor(_ tone: ShellTone) -> Color {
    switch tone {
    case .idle, .focused: .clear
    case .running: Color.theme.harnessComposerLiveHalo
    case .waiting: Color.theme.harnessComposerWaitingHalo
    }
  }
}

/// カード内 full-bleed の予約入力行（`予約 N`＋先頭入力 1 行プレビュー＋`ほか M 件`）。
private struct HarnessComposerQueuedRow: View {
  let inputs: [String]
  /// カード最上段に来るときは、外枠の角丸に合わせて上端を丸める（カード全体はクリップしないため）。
  let isTopEdge: Bool

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      Text(localization.format(.harnessComposerQueuedHeader, inputs.count))
        .font(Font.theme.harnessLogAction)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
      if let first = inputs.first {
        fontResolver.text(
          HarnessTextSanitizer.sanitizeTitle(first, limit: HarnessTextSanitizer.defaultTitleLimit),
          base: Theme.Typography.harnessToolbar
        )
        .font(Font.theme.harnessToolbar)
        .foregroundStyle(Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
      }
      Spacer(minLength: 0)
      if inputs.count > 1 {
        Text(localization.format(.harnessComposerQueuedMore, inputs.count - 1))
          .font(Font.theme.harnessLogAction)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .fixedSize()
      }
    }
    .padding(.horizontal, Theme.Layout.harnessComposerQueuedPadX)
    .padding(.vertical, Theme.Layout.harnessComposerQueuedPadY)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.theme.bgSunken)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
    }
    .clipShape(HarnessComposerCardTopShape(isRounded: isTopEdge))
  }
}

/// カード上段（ライブキャップ・確認カード・最上段の予約入力行）の上端だけを外枠の内側角丸に合わせる形。
struct HarnessComposerCardTopShape: Shape {
  var isRounded = true

  func path(in rect: CGRect) -> Path {
    let radius =
      isRounded ? Theme.Layout.harnessComposerCardRadius - Theme.Stroke.hairline : 0
    return UnevenRoundedRectangle(
      topLeadingRadius: radius,
      bottomLeadingRadius: 0,
      bottomTrailingRadius: 0,
      topTrailingRadius: radius
    )
    .path(in: rect)
  }
}

/// 補完を開いている入力欄の外接矩形。カードの外枠より手前の層へ `/` 補完を重ねる位置合わせに使う。
private struct HarnessComposerInputAnchorKey: PreferenceKey {
  static let defaultValue: Anchor<CGRect>? = nil

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}
