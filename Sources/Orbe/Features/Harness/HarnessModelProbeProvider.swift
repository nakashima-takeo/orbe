import Foundation

/// モデル候補キャッシュの出所。
enum HarnessModelCacheOrigin: Equatable, Sendable {
  /// ACP 接続（稼働中の接続または `session/options`）が返した正本。
  case acp
  /// `agy models` の出力を正規化した近似。標準モデル（`currentValue`）を持たない。
  case cliModels
}

/// モデル候補キャッシュの書き戻し結果。
enum HarnessModelCacheCommitResult: Equatable, Sendable {
  case saved
  /// 実接続由来の正本が既にあるため、近似の候補で上書きしなかった。
  case preservedAuthoritative
  case failed
}

/// 未接続時のモデル候補取得 1 回分の結果。
enum HarnessModelProbeOutcome: Equatable, Sendable {
  case fetched(choice: HarnessModelChoice, origin: HarnessModelCacheOrigin)
  /// 未導入・未認証・`session/options` 未対応・テスト遮断。
  case unavailable(String)
  /// タイムアウト・通信異常・不正応答。
  case failed(String)
}

/// 未接続の CLI からモデル候補を取得する口。
protocol HarnessModelProbeProvider: Sendable {
  func fetchModels(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessModelProbeOutcome

  /// 起動中の全プローブへ同期で停止を要求する（アプリ終了の安全網）。
  func signalImmediateStopAll()
}

/// テスト隔離用のモデル候補プロバイダ生成点。
enum HarnessModelProbeProviderFactory {
  nonisolated(unsafe) static var makeOverride: (() -> any HarnessModelProbeProvider)?

  static func make(
    adapterResolver: HarnessAdapterResolver,
    pathProvider: @escaping @Sendable () -> String = { ShellPATH.shared.value(wait: .settled) },
    timeout: TimeInterval = HarnessStandaloneModelProbeProvider.defaultTimeout
  ) -> any HarnessModelProbeProvider {
    makeOverride?()
      ?? HarnessStandaloneModelProbeProvider(
        adapterResolver: adapterResolver,
        pathProvider: pathProvider,
        timeout: timeout
      )
  }
}

/// テスト環境で外部 CLI の起動を遮断するプロバイダ。
struct BlockedHarnessModelProbeProvider: HarnessModelProbeProvider {
  func fetchModels(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessModelProbeOutcome {
    .unavailable("テスト環境では外部 CLI の起動を遮断しています。")
  }

  func signalImmediateStopAll() {}
}
