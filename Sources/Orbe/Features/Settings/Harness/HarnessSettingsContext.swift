import AppKit
import Foundation

/// ハーネス系設定サブパレットが共有する依存コンテキストと入口定義。
@MainActor
struct HarnessSettingsContext {
  nonisolated static let maxPreviewDisplayScalars = 32_768

  let configStore: HarnessConfigStore
  let workspaceId: UUID
  let workspaceName: String
  let workspaceRootPath: String
  let tabCwd: String?
  let repositoryTarget: HarnessRepositoryTarget?
  /// アクティブ workspace の実効 `harness-default-agent`（ルートスコープ非依存）。
  let effectiveHarnessDefaultAgent: HarnessAgentKind?
  let userRoot: URL
  /// デバウンス予約 seam（返り値のクロージャでキャンセル可能）。既定は DispatchWorkItem(main)。
  let scheduleDebounce: (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
  /// クリップボード書込 seam。既定は NSPasteboard.general。
  let copyToClipboard: (String) -> Void

  init(
    configStore: HarnessConfigStore,
    workspaceId: UUID,
    workspaceName: String,
    workspaceRootPath: String,
    tabCwd: String?,
    repositoryTarget: HarnessRepositoryTarget?,
    effectiveHarnessDefaultAgent: HarnessAgentKind? = nil,
    userRoot: URL = HomeFolder.url,
    scheduleDebounce: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void =
      HarnessSettingsContext.defaultScheduleDebounce,
    copyToClipboard: @escaping (String) -> Void = HarnessSettingsContext.defaultCopyToClipboard
  ) {
    self.configStore = configStore
    self.workspaceId = workspaceId
    self.workspaceName = workspaceName
    self.workspaceRootPath = workspaceRootPath
    self.tabCwd = tabCwd
    self.repositoryTarget = repositoryTarget
    self.effectiveHarnessDefaultAgent = effectiveHarnessDefaultAgent
    self.userRoot = userRoot
    self.scheduleDebounce = scheduleDebounce
    self.copyToClipboard = copyToClipboard
  }

  /// ルートのハーネスセクションへ並べる 3 つのサブパレット入口を生成する。
  func makeEntries() -> [SettingsSubpaletteEntry] {
    [
      SettingsSubpaletteEntry(
        id: .harnessInstructions,
        labelKey: .settingsHarnessInstructionsLabel,
        makeController: { host in
          HarnessInstructionsSubpaletteController(context: self, host: host)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessSharedRules,
        labelKey: .settingsHarnessSharedRulesLabel,
        makeController: { host in
          HarnessSharedRulesSubpaletteController(context: self, host: host)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessPromptPreview,
        labelKey: .settingsHarnessPromptPreviewLabel,
        makeController: { host in
          HarnessPromptPreviewSubpaletteController(context: self, host: host)
        }
      ),
    ]
  }

  /// サブパレット共通のヘッダ右端ピル（解決済み対象名、または未解決ラベル）。
  func targetHeaderPill(l10n: LocalizationStore) -> PaletteModel.HeaderPill {
    guard let target = repositoryTarget else {
      return PaletteModel.HeaderPill(label: l10n.string(.settingsHarnessTargetUnresolved))
    }
    let sanitized = HarnessTextSanitizer.sanitizeTitle(target.displayName, limit: 80)
    return PaletteModel.HeaderPill(label: sanitized.isEmpty ? "/" : sanitized)
  }

  var sanitizedWorkspaceName: String {
    let sanitized = HarnessTextSanitizer.sanitizeTitle(workspaceName, limit: 80)
    return sanitized.isEmpty ? workspaceName : sanitized
  }

  var sanitizedTargetName: String? {
    guard let target = repositoryTarget else { return nil }
    let sanitized = HarnessTextSanitizer.sanitizeTitle(target.displayName, limit: 80)
    return sanitized.isEmpty ? "/" : sanitized
  }

  static func truncateForDisplay(
    _ text: String, maxScalars: Int = maxPreviewDisplayScalars
  ) -> (text: String, truncated: Bool) {
    let scalars = text.unicodeScalars
    guard scalars.count > maxScalars else { return (text, false) }
    let end = scalars.index(scalars.startIndex, offsetBy: maxScalars)
    return (String(scalars[..<end]), true)
  }

  static func abbreviateHomePath(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
  }

  static func sanitizedStoreError(_ error: Error, l10n: LocalizationStore) -> String {
    HarnessTextSanitizer.sanitizeErrorMessage(
      error.localizedDescription, fallback: l10n.string(.settingsHarnessErrSaveFailed))
  }

  static func formatMiBRoundedUp(bytes: Int) -> String {
    let hundredths = ceil(Double(bytes) * 100.0 / Double(HarnessInstructionText.maxBytes))
    return String(format: "%.2f", hundredths / 100.0)
  }

  nonisolated static func defaultScheduleDebounce(
    delay: TimeInterval,
    action: @escaping @MainActor () -> Void
  ) -> () -> Void {
    let work = DispatchWorkItem {
      MainActor.assumeIsolated { action() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    return { work.cancel() }
  }

  nonisolated static func defaultCopyToClipboard(_ text: String) {
    MainActor.assumeIsolated {
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
    }
  }
}
