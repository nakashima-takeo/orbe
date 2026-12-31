import AppKit
import SwiftUI

@Observable final class AppShellModel {
  enum Overlay {
    case none, languageSelect, workspacePalette, workspaceCreate, agentPalette, worktreePalette,
      settingsPalette, onboarding, updateChanges, attentionPalette,
      closedAgentsPalette, help, tabAddMenu, harnessModelPalette, harnessEffortPalette,
      harnessApprovalPolicyPalette, harnessSessionsPalette, harnessUsagePopover,
      harnessStashPopover, harnessQueuePopover

    var harnessPopoverKind: HarnessPopoverAnchorKind? {
      switch self {
      case .harnessModelPalette: .model
      case .harnessEffortPalette: .effort
      case .harnessApprovalPolicyPalette: .approvalPolicy
      case .harnessSessionsPalette: .sessions
      case .harnessUsagePopover: .usage
      case .harnessStashPopover: .stash
      case .harnessQueuePopover: .queue
      default: nil
      }
    }
  }

  let statusModel: StatusRowModel
  let content: NSView
  var contentIsEmpty = false
  var windowIsMain = false
  var windowPinShown = false
  var windowPinFlashToken = 0

  var overlay: Overlay = .none {
    didSet {
      guard overlay != oldValue else { return }
      releaseOverlayModel(leaving: oldValue, entering: overlay)
      onOverlayChange?()
    }
  }
  @ObservationIgnored var onOverlayChange: (() -> Void)?
  var languageSelect: LanguageSelectModel?
  var workspacePalette: WorkspacePaletteModel?
  var workspaceCreate: WorkspaceCreateModel?
  var agentPalette: AgentPaletteModel?
  var worktreePalette: WorktreePaletteModel?
  var worktreePaletteProvider: WorktreePaletteDataProvider?
  var settingsPalette: SettingsPaletteModel?
  var attentionPalette: AttentionPaletteModel?
  var closedAgentsPalette: ClosedAgentsPaletteModel?
  var onboarding: OnboardingModel?
  var help: HelpModel?
  var tabAddMenu: TabAddMenuModel?
  var harnessModelPalette: HarnessModelPaletteModel?
  var harnessEffortPalette: HarnessEffortPaletteModel?
  var harnessApprovalPolicyPalette: HarnessApprovalPolicyPaletteModel?
  var harnessSessionsPalette: HarnessSessionsPaletteModel?
  var harnessUsagePopover: HarnessUsagePopoverModel?
  var harnessStashPopover: HarnessStashPopoverModel?
  var harnessQueuePopover: HarnessQueuePopoverModel?
  var harnessPopoverAnchor: HarnessPopoverAnchorGeometry?
  var harnessPopoverFallbackPlacement: HarnessPopoverPlacement = .above
  var update: UpdateState?

  init(statusModel: StatusRowModel, content: NSView) {
    self.statusModel = statusModel
    self.content = content
  }

  var overlayMustStayOpen: Bool {
    switch overlay {
    case .languageSelect, .onboarding, .updateChanges: true
    case .workspaceCreate: workspaceCreate?.isCloning == true
    case .worktreePalette: worktreePalette?.isBusy == true
    case .none, .workspacePalette, .agentPalette, .settingsPalette, .attentionPalette,
      .closedAgentsPalette, .help, .tabAddMenu, .harnessModelPalette, .harnessEffortPalette,
      .harnessApprovalPolicyPalette, .harnessSessionsPalette, .harnessUsagePopover,
      .harnessStashPopover, .harnessQueuePopover:
      false
    }
  }

  private func releaseOverlayModel(leaving previous: Overlay, entering next: Overlay) {
    switch previous {
    case .none: break
    case .languageSelect: languageSelect = nil
    case .workspacePalette: workspacePalette = nil
    case .workspaceCreate: workspaceCreate = nil
    case .agentPalette: agentPalette = nil
    case .worktreePalette:
      worktreePalette?.clean.cancelRun()
      worktreePalette = nil
      worktreePaletteProvider = nil
    case .settingsPalette, .updateChanges:
      if next != .settingsPalette, next != .updateChanges, let settings = settingsPalette {
        MainActor.assumeIsolated { settings.settleSubpalette() }
        settingsPalette = nil
      }
    case .onboarding: onboarding = nil
    case .attentionPalette: attentionPalette = nil
    case .closedAgentsPalette: closedAgentsPalette = nil
    case .help: help = nil
    case .tabAddMenu: tabAddMenu = nil
    case .harnessModelPalette: harnessModelPalette = nil
    case .harnessEffortPalette: harnessEffortPalette = nil
    case .harnessApprovalPolicyPalette: harnessApprovalPolicyPalette = nil
    case .harnessSessionsPalette: harnessSessionsPalette = nil
    case .harnessUsagePopover: harnessUsagePopover = nil
    case .harnessStashPopover:
      if let popover = harnessStashPopover {
        MainActor.assumeIsolated { popover.commitEditing() }
        harnessStashPopover = nil
      }
    case .harnessQueuePopover: harnessQueuePopover = nil
    }
    if previous.harnessPopoverKind != nil, next.harnessPopoverKind == nil {
      harnessPopoverAnchor = nil
      harnessPopoverFallbackPlacement = .above
    }
  }

  func focusCurrentOverlayField() {
    switch overlay {
    case .none: break
    case .languageSelect: languageSelect?.focus()
    case .workspacePalette: workspacePalette?.focus()
    case .workspaceCreate: workspaceCreate?.focus()
    case .agentPalette: agentPalette?.focus()
    case .worktreePalette: worktreePalette?.focus()
    case .settingsPalette: settingsPalette?.focus()
    case .attentionPalette: attentionPalette?.focus()
    case .closedAgentsPalette: closedAgentsPalette?.focus()
    case .onboarding: onboarding?.focus()
    case .updateChanges: break
    case .help: help?.focus()
    case .tabAddMenu: tabAddMenu?.focus()
    case .harnessModelPalette: MainActor.assumeIsolated { harnessModelPalette?.focus() }
    case .harnessEffortPalette: MainActor.assumeIsolated { harnessEffortPalette?.focus() }
    case .harnessApprovalPolicyPalette:
      MainActor.assumeIsolated { harnessApprovalPolicyPalette?.focus() }
    case .harnessSessionsPalette: MainActor.assumeIsolated { harnessSessionsPalette?.focus() }
    case .harnessUsagePopover: MainActor.assumeIsolated { harnessUsagePopover?.focus() }
    case .harnessStashPopover: MainActor.assumeIsolated { harnessStashPopover?.focus() }
    case .harnessQueuePopover: MainActor.assumeIsolated { harnessQueuePopover?.focus() }
    }
  }
}

struct AppShell: View {
  @Bindable var model: AppShellModel
  let translucency: ChromeTranslucency
  let agentIconResolver: AgentIconResolver
  let fontResolver: ChromeFontResolver
  let localization: LocalizationStore
  @State private var gearGimmick = GearGimmickController()

  var body: some View {
    ZStack {
      BackgroundGlow()
      VStack(spacing: 0) {
        StatusRowView(model: model.statusModel)
          .frame(height: Chrome.barHeight)
          .background(TrafficLightsProbe(model: model.statusModel))
        NSViewContainer(view: model.content)
          .background(model.contentIsEmpty ? translucency.baseFill : Color.clear)
      }
    }
    .overlay(alignment: .bottomTrailing) {
      if let update = model.update, update.toastVisible {
        UpdateToastView(state: update)
          .padding(Theme.Space.bar)
      }
    }
    .overlayPreferenceValue(TopBarSettingsAnchor.self) { anchor in
      GearGimmickOverlay(controller: gearGimmick, anchor: anchor)
    }
    .overlay { overlayView }
    .overlayPreferenceValue(TabAddMenuAnchor.self) { anchors in
      if let menu = model.tabAddMenu {
        TabAddMenuLayer(model: menu, heading: tabAddMenuHeading, anchors: anchors)
      }
    }
    .overlay {
      WindowPinOverlay(shown: model.windowPinShown, flashToken: model.windowPinFlashToken)
    }
    .ignoresSafeArea()
    .environment(\.chromeTranslucency, translucency)
    .environment(\.agentIconResolver, agentIconResolver)
    .environment(\.chromeFontResolver, fontResolver)
    .environment(\.localization, localization)
    .environment(\.windowIsMain, model.windowIsMain)
    .environment(\.tabAddMenuOpen, model.overlay == .tabAddMenu)
    .environment(\.hasActiveOverlay, model.overlay != .none)
    .environment(\.gearGimmick, gearGimmick)
  }

  private var tabAddMenuHeading: String {
    let status = model.statusModel
    return status.strip.plusSegment(for: status.selection).map { status.strip.segments[$0].name }
      ?? ""
  }

  @ViewBuilder private var overlayView: some View {
    switch model.overlay {
    case .none:
      EmptyView()
    case .languageSelect:
      if let m = model.languageSelect { LanguageSelectOverlay(model: m) }
    case .workspacePalette:
      if let palette = model.workspacePalette { PaletteOverlay(model: palette.render) }
    case .workspaceCreate:
      if let create = model.workspaceCreate { WorkspaceCreateOverlay(model: create) }
    case .agentPalette:
      if let palette = model.agentPalette { PaletteOverlay(model: palette.render) }
    case .worktreePalette:
      if let palette = model.worktreePalette { WorktreePaletteOverlay(model: palette) }
    case .settingsPalette:
      if let palette = model.settingsPalette { PaletteOverlay(model: palette.render) }
    case .attentionPalette:
      if let palette = model.attentionPalette { PaletteOverlay(model: palette.render) }
    case .closedAgentsPalette:
      if let palette = model.closedAgentsPalette { PaletteOverlay(model: palette.render) }
    case .onboarding:
      if let onboarding = model.onboarding { OnboardingOverlay(model: onboarding) }
    case .updateChanges:
      if let update = model.update { UpdateChangesOverlay(model: update) }
    case .help:
      if let help = model.help { HelpOverlay(model: help) }
    case .tabAddMenu:
      EmptyView()
    case .harnessModelPalette:
      if let palette = model.harnessModelPalette {
        harnessPopover(
          .model, onDismiss: { palette.onDismiss?() },
          content: { HarnessModelPopoverCard(model: palette, maxHeight: $0) })
      }
    case .harnessEffortPalette:
      if let palette = model.harnessEffortPalette {
        harnessPopover(
          .effort, preferredWidth: palette.preferredWidth, onDismiss: { palette.onDismiss?() },
          content: { HarnessEffortPopoverCard(model: palette, maxHeight: $0) })
      }
    case .harnessApprovalPolicyPalette:
      if let palette = model.harnessApprovalPolicyPalette {
        harnessPopover(
          .approvalPolicy, onDismiss: { palette.onDismiss?() },
          content: { HarnessApprovalPolicyPopoverCard(model: palette, maxHeight: $0) })
      }
    case .harnessSessionsPalette:
      if let palette = model.harnessSessionsPalette {
        harnessPopover(
          .sessions, onDismiss: { palette.onDismiss?() },
          content: { HarnessSessionsPopoverCard(model: palette, maxHeight: $0) })
      }
    case .harnessUsagePopover:
      if let popover = model.harnessUsagePopover {
        harnessPopover(
          .usage, onDismiss: { popover.onDismiss?() },
          content: { HarnessUsagePopoverCard(model: popover, maxHeight: $0) })
      }
    case .harnessStashPopover:
      if let popover = model.harnessStashPopover {
        harnessPopover(
          .stash, onDismiss: { popover.onDismiss?() },
          content: { HarnessStashPopoverCard(model: popover, maxHeight: $0) })
      }
    case .harnessQueuePopover:
      if let popover = model.harnessQueuePopover {
        harnessPopover(
          .queue, onDismiss: { popover.onDismiss?() },
          content: { HarnessQueuePopoverCard(model: popover, maxHeight: $0) })
      }
    }
  }

  private func harnessPopover<Content: View>(
    _ kind: HarnessPopoverAnchorKind,
    preferredWidth: CGFloat? = nil,
    onDismiss: @escaping () -> Void,
    @ViewBuilder content: @escaping (CGFloat) -> Content
  ) -> some View {
    HarnessAnchoredPopoverOverlay(
      kind: kind, preferredWidth: preferredWidth, anchor: model.harnessPopoverAnchor,
      topSafeInset: Chrome.barHeight + Theme.Space.step,
      fallbackPlacement: model.harnessPopoverFallbackPlacement,
      onDismiss: onDismiss, content: content)
  }
}

private struct WindowIsMainKey: EnvironmentKey {
  static let defaultValue = true
}

extension EnvironmentValues {
  var windowIsMain: Bool {
    get { self[WindowIsMainKey.self] }
    set { self[WindowIsMainKey.self] = newValue }
  }
}
