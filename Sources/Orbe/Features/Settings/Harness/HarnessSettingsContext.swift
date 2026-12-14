import AppKit
import Foundation

/// ハーネス系設定サブパレットが共有する依存コンテキスト。
@MainActor
struct HarnessSettingsContext {
  struct UntrustedDisplayPreview: Equatable, Sendable {
    let text: String
    let truncated: Bool
    let containsHiddenCharacters: Bool
  }

  enum UntrustedDisplayMode: Sendable {
    case multilineDocument
    case singleLineCommand
  }

  nonisolated static let maxPreviewDisplayScalars = 32_768

  let configStore: HarnessConfigStore
  let workspaceId: UUID
  let workspaceName: String
  let workspaceRootPath: String
  let tabCwd: String?
  let repositoryTarget: HarnessRepositoryTarget?
  let adapterResolver: HarnessAdapterResolver
  let adapterCoordinator: HarnessAdapterCoordinator
  let userRoot: URL
  /// デバウンス予約 seam（返り値のクロージャでキャンセル可能）。既定は DispatchWorkItem(main)。
  let scheduleDebounce: (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
  /// クリップボード書込 seam。既定は NSPasteboard.general。
  let copyToClipboard: (String) -> Void
  /// 直近接続時の CLI 別モデル候補キャッシュ参照 seam。
  let cachedModelChoice: (HarnessAgentKind) -> HarnessModelChoice?
  /// 前面ライブハーネス入力欄へスキル挿入可能か判定する seam。
  let canInsertIntoComposer: () -> Bool
  /// 前面ライブハーネス入力欄へテキストを前置挿入する seam。
  let insertIntoComposer: (String) -> Bool
  /// 開封時 1 回のバックグラウンドカタログ件数集計 seam。
  let loadCatalogSummaryAsync: @Sendable (HarnessCatalogScanRequest) async -> HarnessCatalogSummary

  init(
    configStore: HarnessConfigStore,
    workspaceId: UUID,
    workspaceName: String,
    workspaceRootPath: String,
    tabCwd: String?,
    repositoryTarget: HarnessRepositoryTarget?,
    adapterResolver: HarnessAdapterResolver = HarnessAdapterResolver(),
    adapterCoordinator: HarnessAdapterCoordinator? = nil,
    userRoot: URL = HomeFolder.url,
    scheduleDebounce: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void =
      HarnessSettingsContext.defaultScheduleDebounce,
    copyToClipboard: @escaping (String) -> Void = HarnessSettingsContext.defaultCopyToClipboard,
    cachedModelChoice: @escaping (HarnessAgentKind) -> HarnessModelChoice? = { _ in nil },
    canInsertIntoComposer: @escaping () -> Bool = { false },
    insertIntoComposer: @escaping (String) -> Bool = { _ in false },
    loadCatalogSummaryAsync:
      @escaping @Sendable (HarnessCatalogScanRequest) async -> HarnessCatalogSummary = {
        await HarnessSettingsContext.defaultLoadCatalogSummary($0)
      }
  ) {
    self.configStore = configStore
    self.workspaceId = workspaceId
    self.workspaceName = workspaceName
    self.workspaceRootPath = workspaceRootPath
    self.tabCwd = tabCwd
    self.repositoryTarget = repositoryTarget
    self.adapterResolver = adapterResolver
    self.adapterCoordinator =
      adapterCoordinator
      ?? HarnessAdapterCoordinator(
        manager: HarnessAdapterManager(isKindInUse: { _ in false })
      )
    self.userRoot = userRoot
    self.scheduleDebounce = scheduleDebounce
    self.copyToClipboard = copyToClipboard
    self.cachedModelChoice = cachedModelChoice
    self.canInsertIntoComposer = canInsertIntoComposer
    self.insertIntoComposer = insertIntoComposer
    self.loadCatalogSummaryAsync = loadCatalogSummaryAsync
  }

  /// パレット 1 開封ごとの可変セッション（非同期件数集計＋入口配列）を生成する。
  func makeSession() -> HarnessSettingsSession {
    HarnessSettingsSession(context: self)
  }

  /// 非同期集計とスキル・役割サブパレットで共用する全件カタログ読込。
  func loadFullCatalog(config: HarnessConfigSnapshot) -> HarnessCatalog {
    Self.loadFullCatalog(
      HarnessCatalogScanRequest(
        userRoot: userRoot,
        repositoryTarget: repositoryTarget,
        tabCwd: tabCwd,
        workspaceRootPath: workspaceRootPath,
        workspaceId: workspaceId,
        configSnapshot: config))
  }

  /// `repositoryTarget == nil` 時は実効パス経由で読み込み、不正パス時の不完全フラグを実行時と一致させる。
  nonisolated static func loadFullCatalog(
    _ request: HarnessCatalogScanRequest
  ) -> HarnessCatalog {
    if let repositoryTarget = request.repositoryTarget {
      return HarnessCatalogLoader.load(
        userRoot: request.userRoot,
        repositoryTarget: repositoryTarget,
        workspaceId: request.workspaceId,
        config: request.configSnapshot)
    }
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: request.tabCwd, workspaceRootPath: request.workspaceRootPath)
    return HarnessCatalogLoader.load(
      userRoot: request.userRoot,
      repositoryPath: effectivePath,
      workspaceId: request.workspaceId,
      config: request.configSnapshot)
  }

  nonisolated static func defaultLoadCatalogSummary(
    _ request: HarnessCatalogScanRequest
  ) async -> HarnessCatalogSummary {
    let detached = Task.detached(priority: .userInitiated) {
      if Task.isCancelled {
        return HarnessCatalogSummary(isConfigAvailable: request.configSnapshot.isAvailable)
      }
      let catalog = loadFullCatalog(request)
      return HarnessCatalogSummary(from: catalog.full)
    }
    return await withTaskCancellationHandler {
      await detached.value
    } onCancel: {
      detached.cancel()
    }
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
    return sanitized.isEmpty ? "-" : sanitized
  }

  var sanitizedTargetName: String? {
    guard let target = repositoryTarget else { return nil }
    let sanitized = HarnessTextSanitizer.sanitizeTitle(target.displayName, limit: 80)
    return sanitized.isEmpty ? "/" : sanitized
  }

  /// 未信頼・長文テキストを 1 パス走査で表示整形する。
  /// 出力スカラー数を `maxScalars` 以内で打ち切りつつ、全文内の不可視・偽装文字の有無も検出する。
  nonisolated static func formatForUntrustedDisplay(
    _ raw: String,
    maxScalars: Int = maxPreviewDisplayScalars,
    mode: UntrustedDisplayMode = .multilineDocument
  ) -> UntrustedDisplayPreview {
    guard !raw.isEmpty else {
      return UntrustedDisplayPreview(text: "", truncated: false, containsHiddenCharacters: false)
    }
    let scalars = raw.unicodeScalars
    var output = String.UnicodeScalarView()
    output.reserveCapacity(min(raw.utf8.count, max(maxScalars, 0)))
    var emitted = 0
    var truncated = false
    var containsHidden = false
    var index = scalars.startIndex

    while index < scalars.endIndex {
      let step = nextDisplayStep(in: scalars, at: index, mode: mode)
      index = step.nextIndex
      if step.piece.isHidden { containsHidden = true }
      if !truncated,
        !appendDisplayPiece(step.piece, maxScalars: maxScalars, to: &output, emitted: &emitted)
      {
        truncated = true
      }
      if truncated && containsHidden { break }
    }
    return UntrustedDisplayPreview(
      text: String(output), truncated: truncated, containsHiddenCharacters: containsHidden)
  }

  private enum DisplayPiece {
    case scalar(UnicodeScalar)
    case hidden(UnicodeScalar)

    var isHidden: Bool {
      if case .hidden = self { return true }
      return false
    }
  }

  private nonisolated static func nextDisplayStep(
    in scalars: String.UnicodeScalarView,
    at index: String.UnicodeScalarView.Index,
    mode: UntrustedDisplayMode
  ) -> (piece: DisplayPiece, nextIndex: String.UnicodeScalarView.Index) {
    let scalar = scalars[index]
    let next = scalars.index(after: index)
    if mode == .multilineDocument, scalar == "\r", next < scalars.endIndex, scalars[next] == "\n" {
      return (.scalar("\n"), scalars.index(after: next))
    }
    return (
      isHiddenOrSpoofingScalar(scalar, mode: mode) ? .hidden(scalar) : .scalar(scalar), next
    )
  }

  private nonisolated static func appendDisplayPiece(
    _ piece: DisplayPiece,
    maxScalars: Int,
    to output: inout String.UnicodeScalarView,
    emitted: inout Int
  ) -> Bool {
    switch piece {
    case .scalar(let scalar):
      guard emitted + 1 <= maxScalars else { return false }
      output.append(scalar)
      emitted += 1
      return true
    case .hidden(let scalar):
      let escaped = String(format: "\\u{%04X}", scalar.value)
      let count = escaped.unicodeScalars.count
      guard emitted + count <= maxScalars else { return false }
      output.append(contentsOf: escaped.unicodeScalars)
      emitted += count
      return true
    }
  }

  private nonisolated static func isHiddenOrSpoofingScalar(
    _ scalar: UnicodeScalar, mode: UntrustedDisplayMode
  ) -> Bool {
    switch mode {
    case .multilineDocument:
      if scalar == "\n" || scalar == "\t" { return false }
      // 絵文字合成（ZWJ / VS15 / VS16）の誤検知を避けて除外し、Default_Ignorable 外の注釈書式を捕捉する。
      switch scalar.value {
      case 0x200D, 0xFE0E, 0xFE0F:
        return false
      case 0xFFF9...0xFFFB:
        return true
      default:
        break
      }
      let props = scalar.properties
      if props.isDefaultIgnorableCodePoint || props.isBidiControl { return true }
      switch props.generalCategory {
      case .control, .lineSeparator, .paragraphSeparator:
        return true
      default:
        return false
      }
    case .singleLineCommand:
      if (0xFFF9...0xFFFB).contains(scalar.value) { return true }
      let props = scalar.properties
      if props.isDefaultIgnorableCodePoint || props.isBidiControl { return true }
      switch props.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator:
        return true
      case .spaceSeparator:
        return scalar.value != 0x20
      default:
        return false
      }
    }
  }

  nonisolated static func abbreviateHomePath(_ path: String) -> String {
    let abbreviated = (path as NSString).abbreviatingWithTildeInPath
    return HarnessTextSanitizer.sanitizeTitle(abbreviated, limit: 1024)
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
