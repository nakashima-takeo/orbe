import Foundation

/// 設定パレットの委譲型サブ画面識別子。
enum SettingsSubpaletteID: Hashable, Sendable {
  case harnessInstructions
  case harnessSharedRules
  case harnessSkills
  case harnessRoles
  case harnessAdapters
  case harnessPromptPreview
}

/// ルートのハーネスセクションへ登録する委譲型サブ画面の入口定義。
struct SettingsSubpaletteEntry {
  typealias ControllerFactory =
    @MainActor (SettingsSubpaletteHost) -> any SettingsSubpaletteController

  let id: SettingsSubpaletteID
  let labelKey: L10nKey
  let detail: (LocalizationStore) -> String?
  let makeController: ControllerFactory

  init(
    id: SettingsSubpaletteID,
    labelKey: L10nKey,
    detail: @escaping (LocalizationStore) -> String? = { _ in nil },
    makeController: @escaping ControllerFactory
  ) {
    self.id = id
    self.labelKey = labelKey
    self.detail = detail
    self.makeController = makeController
  }
}

/// 委譲型サブ画面コントローラから設定パレット本体へ要求する操作境界。
@MainActor
final class SettingsSubpaletteHost {
  private weak var owner: SettingsPaletteModel?
  let localization: LocalizationStore

  init(owner: SettingsPaletteModel, localization: LocalizationStore) {
    self.owner = owner
    self.localization = localization
  }

  var selectedIndex: Int {
    owner?.subpaletteSelectedIndex ?? 0
  }

  var query: String {
    owner?.subpaletteQuery ?? ""
  }

  var globalSettings: SettingsLayer {
    owner?.values.global ?? SettingsLayer()
  }

  var workspaceOverrideSettings: SettingsLayer {
    owner?.values.override ?? SettingsLayer()
  }

  var effectiveWorkspaceSettings: EffectiveSettings {
    owner?.values.activeWorkspaceEffective ?? EffectiveSettings(SettingsLayer())
  }

  func applySetting(_ change: SettingChange, scope: SettingsScope) {
    owner?.assign(change, scope: scope)
  }

  func isRowEnabled(at index: Int) -> Bool {
    owner?.isSubpaletteRowEnabled(at: index) ?? false
  }

  func requestRebuild(refocus: Bool = false) {
    owner?.rebuildFromSubpalette(refocus: refocus)
  }

  func requestChromeSync() {
    owner?.syncSubpaletteChrome()
  }

  func focus() {
    owner?.focus()
  }

  func returnToRoot() {
    owner?.leaveSubpaletteToRoot()
  }

  func dismissPalette() {
    owner?.dismissFromSubpalette()
  }
}

/// 設定パレットの委譲型サブ画面コントローラ契約。
@MainActor
protocol SettingsSubpaletteController: AnyObject {
  var id: SettingsSubpaletteID { get }

  /// `PaletteModel` 全体を描画投影し、必要なら初期選択 index を返す（変更不要なら nil）。
  func render(into palette: PaletteModel) -> Int?

  /// `customBody` を維持したままセグメント・ピル・ヒントだけを軽量同期する。
  func syncChrome(into palette: PaletteModel)

  func handleActivate()
  func handleLeft()
  func handleRight() -> Bool
  /// true でコントローラ内の 1 段戻りを消費済み、false で親が root へ戻す。
  func handleEscape() -> Bool
  func handleDelete()
  func handleTab(forward: Bool) -> Bool
  func handleTapSegment(_ index: Int)
  func handleQueryChange()
  func handleSelectionChanged(_ index: Int)

  /// 画面離脱・オーバーレイ差し替え・アプリ終了時の同期フラッシュ口（冪等）。
  func willLeave()
}

extension SettingsSubpaletteController {
  func syncChrome(into palette: PaletteModel) {}
  func handleActivate() {}
  func handleLeft() {}
  func handleRight() -> Bool { false }
  func handleEscape() -> Bool { false }
  func handleDelete() {}
  func handleTab(forward: Bool) -> Bool { false }
  func handleTapSegment(_ index: Int) {}
  func handleQueryChange() {}
  func handleSelectionChanged(_ index: Int) {}
  func willLeave() {}
}
