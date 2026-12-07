import SwiftUI

/// Cmd+Shift+A で開くエージェント起動パレットの状態機械（ドリルイン式）。
///
/// - 一覧: アクティブ workspace で利用可能なエージェント（PATH 検出 ∪ 実効カスタム起動コマンド）を ↑↓ で選択、Enter で新タブ起動、
///   → で詳細メニューに潜る、← / Esc で閉じる。● はデフォルト（Cmd+Shift+C の起動対象）。
///   breadcrumb を供給しないため、カードはヘッダなしで行リストから始まる。
/// - 詳細メニュー（デフォルトに設定）: 「‹ <コマンド>」ヘッダ。Enter で実行して一覧へ戻る、
///   ← か Esc で一覧へ戻る。
/// - 利用可能なエージェントがゼロのときは情報行だけを出す（空状態）。
///
/// 描画は `PaletteOverlay`/`PaletteCard`（`AppShell` の `.overlay` が compose）。入力欄を持たず、
/// カード自身が `.focusable()` でキーを捕捉する。本モデルが意味を駆動し `render` へ立て下げる。
@Observable final class AgentPaletteModel {
  var onLaunch: ((AgentLaunchOption) -> Void)?
  var onSetDefault: ((AgentLaunchOption) -> Void)?
  var onDismiss: (() -> Void)?

  /// CLI 検出が未完了か（初回検出 in-flight 中で外部 CLI 未検出かつ harness 明示でないとき検出中を見せる）。
  var detecting = false { didSet { rebuild() } }

  let render = PaletteModel()
  private var agents: [AgentLaunchOption] = []
  private var defaultCommand: String?
  private var submenuAgent: AgentLaunchOption?  // nil = 一覧
  /// 現在言語（提示元 AgentLauncher が所有ストアを渡す。preview/test の既定は systemDefault）。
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

  /// キー操作を受けるため focusToken を進めて first responder を確定させる。
  func focus() { render.focus() }

  /// 利用可能候補とデフォルト（Cmd+Shift+C の起動対象）を反映して再描画する
  /// （開いたまま裏の再検出が届いたときの再読込にも使う）。
  func setAgents(_ agents: [AgentLaunchOption], defaultCommand: String?) {
    self.agents = agents
    self.defaultCommand = defaultCommand
    if let command = submenuAgent?.command {
      submenuAgent = agents.first(where: { $0.command == command })  // 再検出で消えたら一覧へ
    }
    rebuild()
  }

  private var isShowingDetecting: Bool {
    AgentLauncher.isInitialCLIDetectionPending(
      hasResolvedCatalog: !detecting,
      hasCLI: agents.contains(where: \.isCLI),
      configuredDefault: defaultCommand
    )
  }

  // MARK: - 描画

  private func rebuild() {
    if let agent = submenuAgent {
      render.breadcrumb = "‹ " + agent.displayName(l10n: localization)
      render.hint = localization.string(.wsPaletteHintSubmenu)
      render.rows = [PaletteModel.RowItem(label: localization.string(.agentPaletteSetDefault))]
    } else if isShowingDetecting {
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

  // MARK: - 操作の意味（キー意図とテストの両方がここを駆動する）

  func activate() {
    if let agent = submenuAgent {
      onSetDefault?(agent)
      backToList()
    } else if !isShowingDetecting, agents.indices.contains(render.selected) {
      onLaunch?(agents[render.selected])
    }
  }

  func drillIn() {
    guard submenuAgent == nil, !isShowingDetecting, agents.indices.contains(render.selected) else {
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
