import Foundation

/// ACP アダプタの解決・Registry 取得・検証・導入・削除エラー。
enum HarnessAdapterError: Error, LocalizedError, Equatable, Sendable {
  case stateDirectoryUnavailable
  case networkBlockedInTest
  case cancelled
  case operationInProgress(HarnessAgentKind)
  case invalidCustomCommand(HarnessAgentKind, String)
  case unsafeManagedPath(String)
  case corruptManagedAdapter(HarnessAgentKind, String)
  case missingNodeRuntime(HarnessAgentKind)
  case missingNodeToolchain(missing: [String])
  case noAdapterInstalled
  case adapterNotInstalled(HarnessAgentKind)
  case alreadyUpToDate(HarnessAgentKind, installed: HarnessSemVer, requested: HarnessSemVer)
  case downgradeNotAllowed(HarnessAgentKind, installed: HarnessSemVer, requested: HarnessSemVer)
  case unsupportedPlatform(String)
  case unsupportedDistribution(HarnessAgentKind)
  case unsupportedDistributionSwitch(HarnessAgentKind)
  case duplicateRegistryEntry(String)
  case missingRegistryEntry(String)
  case invalidRegistryFormat(String)
  case insecureURL(String)
  case tooManyRedirects(Int)
  case httpError(statusCode: Int)
  case responseTooLarge(limitBytes: Int64)
  case networkError(String)
  case checksumMismatch(expected: String, actual: String)
  case invalidChecksum(String)
  case invalidArchive(String)
  case invalidRelativePath(String)
  case invalidEnvironmentVariable(String)
  case invalidPackageSpec(String)
  case packageInstallFailed(String)
  case invalidInstalledPackage(String)
  case ioFailure(String)

  var errorDescription: String? {
    switch self {
    case .stateDirectoryUnavailable:
      "状態ディレクトリの場所を解決できません。"
    case .networkBlockedInTest:
      "テスト環境では外部ネットワーク通信およびパッケージ導入が遮断されています。"
    case .cancelled:
      "操作はキャンセルされました。"
    case .operationInProgress(let kind):
      "\(kind.rawValue) のアダプタ操作が進行中です。"
    case .invalidCustomCommand(let kind, let detail):
      "\(kind.rawValue) のカスタムアダプタコマンド構文が不正です: \(Self.sanitizeErrorDetail(detail))"
    case .unsafeManagedPath(let detail):
      "管理導入先のパスが安全ではありません: \(Self.sanitizeErrorDetail(detail))"
    case .corruptManagedAdapter(let kind, let detail):
      "\(kind.rawValue) の管理導入済みアダプタが破損しています: \(Self.sanitizeErrorDetail(detail))"
    case .missingNodeRuntime(let kind):
      "\(kind.rawValue) の管理導入済みアダプタ起動に必要な node が PATH に見つかりません。"
    case .missingNodeToolchain(let missing):
      "npx 配布アダプタの導入に必要なツールが見つかりません: \(Self.sanitizeErrorDetail(missing.joined(separator: ", ")))"
    case .noAdapterInstalled:
      "利用可能な ACP アダプタが見つかりません。"
    case .adapterNotInstalled(let kind):
      "\(kind.rawValue) の ACP アダプタが見つかりません。"
    case .alreadyUpToDate(let kind, let installed, _):
      "\(kind.rawValue) は最新版（\(installed)）が導入済みです。"
    case .downgradeNotAllowed(let kind, let installed, let requested):
      "\(kind.rawValue) は導入済み版（\(installed)）より古い版（\(requested)）へ更新できません。"
    case .unsupportedPlatform(let detail):
      "非対応のプラットフォームです: \(Self.sanitizeErrorDetail(detail))"
    case .unsupportedDistribution(let kind):
      "\(kind.rawValue) に対応する配布形式がありません。"
    case .unsupportedDistributionSwitch(let kind):
      "\(kind.rawValue) は binary 配布から npx 配布へ自動切替できません。"
    case .duplicateRegistryEntry(let id):
      "Registry に対象エントリが重複しています: \(Self.sanitizeErrorDetail(id))"
    case .missingRegistryEntry(let id):
      "Registry に対象エントリが見つかりません: \(Self.sanitizeErrorDetail(id))"
    case .invalidRegistryFormat(let detail):
      "Registry の形式が不正です: \(Self.sanitizeErrorDetail(detail))"
    case .insecureURL(let raw):
      "HTTPS 以外の URL または資格情報付き URL は許可されていません: \(Self.redactURLDetail(raw))"
    case .tooManyRedirects(let limit):
      "HTTP リダイレクト回数が上限（\(limit)）を超えました。"
    case .httpError(let statusCode):
      "HTTP 応答エラーが発生しました（ステータス \(statusCode)）。"
    case .responseTooLarge(let limitBytes):
      "応答サイズが上限（\(limitBytes) バイト）を超えました。"
    case .networkError(let detail):
      "ネットワーク通信に失敗しました: \(Self.sanitizeErrorDetail(detail))"
    case .checksumMismatch(let expected, let actual):
      "SHA-256 チェックサムが一致しません（期待: \(Self.sanitizeErrorDetail(expected))、実際: \(Self.sanitizeErrorDetail(actual))）。"
    case .invalidChecksum(let detail):
      "SHA-256 チェックサムの指定が不正です: \(Self.sanitizeErrorDetail(detail))"
    case .invalidArchive(let detail):
      "アーカイブの検証に失敗しました: \(Self.sanitizeErrorDetail(detail))"
    case .invalidRelativePath(let path):
      "相対パスが不正です: \(Self.sanitizeErrorDetail(path))"
    case .invalidEnvironmentVariable(let detail):
      "環境変数の指定が不正です: \(Self.sanitizeErrorDetail(detail))"
    case .invalidPackageSpec(let spec):
      "npm パッケージ指定が不正です: \(Self.sanitizeErrorDetail(spec))"
    case .packageInstallFailed(let detail):
      "npm パッケージの導入に失敗しました: \(Self.sanitizeErrorDetail(detail))"
    case .invalidInstalledPackage(let detail):
      "導入済み npm パッケージの検証に失敗しました: \(Self.sanitizeErrorDetail(detail))"
    case .ioFailure(let detail):
      "ファイル操作に失敗しました: \(Self.sanitizeErrorDetail(detail))"
    }
  }

  private static func sanitizeErrorDetail(_ raw: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }

  private static func redactURLDetail(_ raw: String) -> String {
    HarnessAdapterURLPolicy.redactForError(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}
