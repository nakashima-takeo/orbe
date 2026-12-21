import SwiftUI

/// TopBar 右端に常設する設定歯車ボタン（22×20・角丸 5・14pt 建築的 6 歯・フォーカス非奪取・固定ツールチップ）。
struct TopBarSettingsButton: View {
  let tooltip: String
  let windowIsMain: Bool
  let onTap: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.gearGimmick) private var gimmick
  @Environment(\.hasActiveOverlay) private var hasActiveOverlay
  @State private var hovering = false
  @State private var hoverConsumed = false

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 5)
        .fill(hovering ? Color.theme.surfaceInk.opacity(0.08) : Color.clear)
        .animation(surfaceAnimation, value: hovering)

      GearGlyph(size: GearGimmickTrack.gearSize, color: glyphColor, fillOpacity: fillOpacity)
        .animation(hoverVisualAnimation, value: isEngaged)
        .rotationEffect(.degrees(rotationAngle))
        .animation(spinAnimation, value: rotationAngle)
        .opacity(isGimmickActive ? 0 : 1)
        .animation(nil, value: isGimmickActive)
    }
    .frame(width: 22, height: 20)
    .fixedSize()
    .contentShape(Rectangle())
    .anchorPreference(key: TopBarSettingsAnchor.self, value: .bounds) { $0 }
    .onTapGesture { handleTap() }
    .onHover { inside in
      hovering = inside
      if !inside, !hasActiveOverlay { hoverConsumed = false }
    }
    .task(id: shouldDwell) {
      guard shouldDwell else { return }
      let policy = GearGimmickPolicy.live
      try? await Task.sleep(for: .seconds(policy.dwellSeconds))
      guard !Task.isCancelled, shouldDwell else { return }
      hoverConsumed = true
      gimmick?.trigger(policy: policy)
    }
    .help(tooltip)
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(tooltip)
    .accessibilityAction { handleTap() }
  }

  private var isGimmickActive: Bool { gimmick?.isActive ?? false }
  private var isEngaged: Bool { hovering || isGimmickActive }
  private var shouldAnimate: Bool { windowIsMain && !reduceMotion && !hasActiveOverlay }
  private var canTrigger: Bool {
    gimmick != nil && windowIsMain && !reduceMotion && !hasActiveOverlay
  }
  private var shouldDwell: Bool {
    hovering && canTrigger && !hoverConsumed && !isGimmickActive
  }

  private var glyphColor: Color {
    if isEngaged { return Color.theme.textPrimary }
    return windowIsMain ? Color.theme.textMuted : Color.theme.textMutedInactive
  }

  private var fillOpacity: Double { isEngaged ? 0.27 : 0.15 }
  private var rotationAngle: Double { isEngaged && shouldAnimate ? 90 : 0 }

  private var surfaceAnimation: Animation? {
    guard shouldAnimate else { return nil }
    let (p1, p2) = Theme.Motion.easing
    return .timingCurve(p1.x, p1.y, p2.x, p2.y, duration: Theme.Motion.quick)
  }

  private var hoverVisualAnimation: Animation? {
    guard shouldAnimate else { return nil }
    let (p1, p2) = Theme.Motion.easing
    return .timingCurve(p1.x, p1.y, p2.x, p2.y, duration: Theme.Motion.base)
  }

  private var spinAnimation: Animation? {
    guard shouldAnimate else { return nil }
    return .spring(duration: 0.44, bounce: 0.35)
  }

  private func handleTap() {
    if hovering { hoverConsumed = true }
    gimmick?.cancel()
    onTap()
  }
}
