import SwiftUI

@Observable final class OnboardingModel {
  enum Status { case waiting, installing, done, failed, skipped }
  enum Phase { case select, installing }

  var phase: Phase = .select
  var detecting: Bool = false
  var agentCommands: [String] = []
  var selected = 0
  var statuses: [String: Status] = [:]
  var focusToken = 0

  var onBegin: () -> Void = {}

  func focus() { focusToken &+= 1 }

  func setCommands(_ commands: [String]) {
    agentCommands = commands
    if selected >= commands.count { selected = 0 }
  }

  func beginInstalling() {
    phase = .installing
    statuses = Dictionary(uniqueKeysWithValues: agentCommands.map { ($0, Status.waiting) })
  }

  func setStatus(_ command: String, _ status: Status) {
    statuses[command] = status
  }

  func move(_ direction: Int) {
    guard phase == .select, !agentCommands.isEmpty else { return }
    selected = min(max(0, selected + direction), agentCommands.count - 1)
  }

  func jump(_ d: Int) {
    guard phase == .select, !agentCommands.isEmpty else { return }
    selected = d < 0 ? 0 : agentCommands.count - 1
  }

  func activate() {
    guard phase == .select, !detecting else { return }
    onBegin()
  }

  func activate(at index: Int) {
    guard agentCommands.indices.contains(index) else { return }
    selected = index
    activate()
  }

  var settledCount: Int {
    agentCommands.filter { command in
      guard let status = statuses[command] else { return false }
      return status != .waiting && status != .installing
    }.count
  }
  var hasFailures: Bool {
    agentCommands.contains { statuses[$0] == .failed }
  }
  var hasInstalls: Bool {
    agentCommands.contains { statuses[$0] == .done }
  }
}

struct OnboardingCard: View {
  @Bindable var model: OnboardingModel
  @Environment(\.localization) private var l10n

  var body: some View {
    GlassPanel(level: .settings) {
      VStack(alignment: .leading, spacing: Theme.Space.bar) {
        Text(title)
          .font(Font.theme.title)
          .foregroundStyle(Color.theme.textPrimary)

        VStack(spacing: 0) {
          switch model.phase {
          case .select: selectRows
          case .installing: installingRows
          }
        }

        HStack(spacing: Theme.Space.beat) {
          Text(hint)
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textMuted)
          Spacer(minLength: 0)
          if model.phase == .select, !model.detecting {
            Button(l10n.string(.onboardingBegin)) { model.activate() }
              .buttonStyle(DSPrimaryButtonStyle())
          }
        }
      }
      .padding(Theme.Space.phrase)
      .frame(width: 440, alignment: .leading)
    }
  }

  @ViewBuilder private var selectRows: some View {
    if model.detecting {
      HStack(spacing: Theme.Space.beat) {
        ProgressView().controlSize(.small)
        Text(l10n.string(.onboardingDetecting))
          .font(Font.theme.label)
          .foregroundStyle(Color.theme.textMuted)
        Spacer(minLength: 0)
      }
      .padding(.vertical, Theme.Space.step)
      .padding(.horizontal, Theme.Space.beat)
    } else if model.agentCommands.isEmpty {
      PaletteRow(
        title: l10n.string(.agentNotFoundCLI),
        showsChevron: false, kind: .info)
    } else {
      PaletteRow(title: l10n.string(.onboardingIntro), showsChevron: false, kind: .info)
      ForEach(Array(model.agentCommands.enumerated()), id: \.offset) { i, command in
        PaletteRow(
          title: command, selected: i == model.selected, showsChevron: false,
          action: { model.activate(at: i) }, onHoverEnter: { model.selected = i })
      }
    }
  }

  @ViewBuilder private var installingRows: some View {
    ForEach(Array(model.agentCommands.enumerated()), id: \.offset) { _, command in
      let status = model.statuses[command] ?? .waiting
      HStack(spacing: Theme.Space.beat) {
        StatusIcon(status: status)
          .frame(width: 16, height: 16)
        Text(command)
          .font(Font.theme.label)
          .foregroundStyle(Color.theme.textSecondary)
          .strikethrough(status == .skipped)
        Spacer(minLength: 0)
        Text(statusLabel(status))
          .font(Font.theme.caption)
          .foregroundStyle(Color.theme.textMuted)
      }
      .padding(.vertical, Theme.Space.step)
      .padding(.horizontal, Theme.Space.beat)
    }
  }

  private var title: String {
    switch model.phase {
    case .select: return l10n.string(.onboardingWelcome)
    case .installing:
      return l10n.format(.onboardingInstalling, model.settledCount, model.agentCommands.count)
    }
  }

  private var hint: String {
    switch model.phase {
    case .select:
      if model.detecting { return l10n.string(.onboardingHintDetecting) }
      return model.agentCommands.isEmpty
        ? l10n.string(.onboardingHintBegin) : l10n.string(.onboardingHintSelectBegin)
    case .installing: return ""
    }
  }

  private func statusLabel(_ status: OnboardingModel.Status) -> String {
    switch status {
    case .waiting: return l10n.string(.onboardingStatusWaiting)
    case .installing: return l10n.string(.onboardingStatusInstalling)
    case .done: return l10n.string(.onboardingStatusDone)
    case .failed: return l10n.string(.onboardingStatusFailed)
    case .skipped: return l10n.string(.onboardingStatusSkipped)
    }
  }
}

private struct StatusIcon: View {
  let status: OnboardingModel.Status

  var body: some View {
    switch status {
    case .waiting:
      Image(systemName: "circle.fill")
        .font(.system(size: 6))
        .foregroundStyle(Color.theme.textMuted)
    case .installing:
      ProgressView().controlSize(.small)
    case .done:
      Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.theme.success)
    case .failed:
      Image(systemName: "xmark.circle.fill").foregroundStyle(Color.theme.danger)
    case .skipped:
      Image(systemName: "minus.circle").foregroundStyle(Color.theme.textMuted)
    }
  }
}

struct OnboardingOverlay: View {
  @Bindable var model: OnboardingModel
  @FocusState private var focused: Bool

  var body: some View {
    ZStack {
      Scrim(strength: .strong)
        .contentShape(Rectangle())
      OnboardingCard(model: model)
    }
    .ignoresSafeArea()
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onKeyPress { press in
      switch press.key {
      case .upArrow:
        if press.modifiers.contains(.command) { model.jump(-1) } else { model.move(-1) }
        return .handled
      case .downArrow:
        if press.modifiers.contains(.command) { model.jump(1) } else { model.move(1) }
        return .handled
      default:
        return .ignored
      }
    }
    .onKeyPress(.return) {
      model.activate(); return .handled
    }
    .onChange(of: model.focusToken, initial: true) { focused = true }
  }
}

#Preview("Onboarding — select") {
  let model = OnboardingModel()
  model.agentCommands = ["claude", "codex", "agy"]
  model.selected = 0
  return OnboardingCard(model: model).padding(Theme.Space.phrase)
}
