import Foundation

enum SettingsSubpaletteID: Hashable, Sendable {
  case harnessInstructions
  case harnessSharedRules
  case harnessRepositoryTrust
  case harnessPlugins
  case harnessStandalone
  case harnessAdapters
  case harnessPromptPreview
  case harnessFallback
  case remoteAccess
}

struct SettingsSubpaletteEntry {
  typealias ControllerFactory =
    @MainActor (SettingsSubpaletteHost) -> any SettingsSubpaletteController

  let id: SettingsSubpaletteID
  let labelKey: L10nKey
  let searchKeywordKeys: [L10nKey]
  let detail: (LocalizationStore) -> String?
  let makeController: ControllerFactory

  init(
    id: SettingsSubpaletteID,
    labelKey: L10nKey,
    searchKeywordKeys: [L10nKey] = [],
    detail: @escaping (LocalizationStore) -> String? = { _ in nil },
    makeController: @escaping ControllerFactory
  ) {
    self.id = id
    self.labelKey = labelKey
    self.searchKeywordKeys = searchKeywordKeys
    self.detail = detail
    self.makeController = makeController
  }
}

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

  var globalSettings: SettingsLayer {
    owner?.values.global ?? SettingsLayer()
  }

  var workspaceOverrideSettings: SettingsLayer {
    owner?.values.override ?? SettingsLayer()
  }

  var effectiveWorkspaceSettings: EffectiveSettings {
    owner?.values.activeWorkspaceEffective ?? EffectiveSettings(SettingsLayer())
  }

  var values: ScopedSettingsValues {
    owner?.values ?? ScopedSettingsValues()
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

@MainActor
protocol SettingsSubpaletteController: AnyObject {
  var id: SettingsSubpaletteID { get }

  func render(into palette: PaletteModel) -> Int?

  func syncChrome(into palette: PaletteModel)

  func handleActivate()
  func handleLeft()
  func handleRight() -> Bool
  func handleEscape() -> Bool
  func handleDelete()
  func handleTab(forward: Bool) -> Bool
  func handleOptionUp() -> Bool
  func handleOptionDown() -> Bool
  func handleTapSegment(_ index: Int)
  func handleQueryChange()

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
  func handleOptionUp() -> Bool { false }
  func handleOptionDown() -> Bool { false }
  func handleTapSegment(_ index: Int) {}
  func handleQueryChange() {}
  func willLeave() {}
}
