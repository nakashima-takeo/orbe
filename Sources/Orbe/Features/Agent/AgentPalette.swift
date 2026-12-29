import SwiftUI

@Observable final class AgentPaletteModel {
  var onLaunch: ((AgentLaunchOption) -> Void)?
  var onSetDefault: ((AgentLaunchOption) -> Void)?
  var onDismiss: (() -> Void)?

  private(set) var isDetecting = false

  let render = PaletteModel()
  private var agents: [AgentLaunchOption] = []
  private var defaultCommand: String?
  private var submenuAgent: AgentLaunchOption?
  private let localization: LocalizationStore

  init(localization: LocalizationStore = LocalizationStore(language: .systemDefault)) {
    self.localization = localization
    render.onScrimTap = { [weak self] in self?.onDismiss?() }
    render.onTapRow = { [weak self] i in
      self?.render.selected = i
      self?.activate()
    }
    render.onUp = { [weak self] in self?.render.move(-1) }
    render.onDown = { [weak self] in self?.render.move(1) }
    render.onJumpTop = { [weak self] in self?.render.jump(-1) }
    render.onJumpBottom = { [weak self] in self?.render.jump(1) }
    render.onActivate = { [weak self] in self?.activate() }
    render.onLeft = { [weak self] in self?.goBack() }
    render.onRight = { [weak self] in
      self?.drillIn()
      return true
    }
    render.onEscape = { [weak self] in self?.goBack() }
    rebuild()
  }

  func focus() { render.focus() }

  func setAgents(
    _ agents: [AgentLaunchOption], defaultCommand: String?, isDetecting: Bool = false
  ) {
    self.agents = agents
    self.defaultCommand = defaultCommand
    self.isDetecting = isDetecting
    if let command = submenuAgent?.command {
      submenuAgent = agents.first(where: { $0.command == command })
    }
    rebuild()
  }

  private func rebuild() {
    if let agent = submenuAgent {
      render.breadcrumb = "‹ " + agent.displayName(l10n: localization)
      render.hint = localization.string(.wsPaletteHintSubmenu)
      render.rows = [PaletteModel.RowItem(label: localization.string(.agentPaletteSetDefault))]
    } else if isDetecting {
      render.breadcrumb = nil
      render.hint = localization.string(.onboardingHintDetecting)
      render.rows = [
        PaletteModel.RowItem(label: localization.string(.onboardingDetecting), enabled: false)
      ]
    } else {
      render.breadcrumb = nil
      render.hint = localization.string(.agentPaletteHintList)
      render.rows =
        agents.isEmpty
        ? [
          PaletteModel.RowItem(
            label: localization.string(.agentNotFoundCLI), enabled: false)
        ]
        : agents.map {
          PaletteModel.RowItem(
            label: ($0.command == defaultCommand ? "● " : "  ")
              + $0.displayName(l10n: localization),
            chevron: true)
        }
    }
    render.clampSelection()
  }

  func activate() {
    if let agent = submenuAgent {
      onSetDefault?(agent)
      backToList()
    } else if !isDetecting, agents.indices.contains(render.selected) {
      onLaunch?(agents[render.selected])
    }
  }

  func drillIn() {
    guard submenuAgent == nil, !isDetecting, agents.indices.contains(render.selected) else {
      return
    }
    submenuAgent = agents[render.selected]
    render.selected = 0
    rebuild()
  }

  func goBack() {
    if submenuAgent != nil {
      backToList()
    } else {
      onDismiss?()
    }
  }

  private func backToList() {
    submenuAgent = nil
    render.selected = 0
    rebuild()
  }
}
