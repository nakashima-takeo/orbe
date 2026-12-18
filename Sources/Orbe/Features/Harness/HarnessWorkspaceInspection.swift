import Foundation

/// workspace 1 つ分のアダプタ診断（実効設定・ドラフト環境・既定 CLI の解決結果）。
/// 新規タブの初期化・初回接続・中断・非同期失敗の確定・調停が同じ組み立てを共有する。
struct HarnessWorkspaceInspection {
  let settings: EffectiveSettings
  let environment: HarnessDraftEnvironment
  let defaultKindResult: Result<HarnessAgentKind, HarnessAdapterError>

  /// 取得済みのアダプタ診断から組み立てる（I/O なし）。
  init(settings: EffectiveSettings, adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]) {
    self.settings = settings
    environment = HarnessDraftEnvironment(
      defaultModels: settings.harnessDefaultModels, adapterStatuses: adapterStatuses)
    defaultKindResult = HarnessAdapterResolver.resolveDefaultKind(
      from: adapterStatuses, settings: settings)
  }

  /// 3 CLI のアダプタを 1 回の `ShellPATH` で診断する。
  static func make(
    settings: EffectiveSettings,
    resolver: HarnessAdapterResolver,
    path: String? = nil
  ) -> Self {
    Self(settings: settings, adapterStatuses: resolver.inspectAll(settings: settings, path: path))
  }

  var resolvedDefaultKind: HarnessAgentKind? { try? defaultKindResult.get() }

  var approvalPolicy: HarnessApprovalPolicy { settings[SettingKeys.harnessApprovalPolicy] }

  /// 未明示の CLI・承認ポリシーを最新の解決結果へ追従させる。戻り値は未明示の CLI が変わったか。
  @discardableResult
  func applyImplicit(to draft: inout HarnessDraftConfig) -> Bool {
    draft.applyImplicit(
      resolvedKind: .set(resolvedDefaultKind), approvalPolicy: .set(approvalPolicy))
  }

  /// 未明示項目を追従させたうえで初回接続失敗を裁定し直す（非同期失敗の確定と調停で共有する）。
  func refreshFreshDraft(
    _ draft: inout HarnessDraftConfig,
    failure: HarnessConnectFailure?
  ) -> HarnessConnectFailure? {
    let kindChanged = applyImplicit(to: &draft)
    return Self.resolveFreshFailure(
      updatedDraft: draft, environment: environment, defaultKindResult: defaultKindResult,
      currentFailure: failure, kindChanged: kindChanged)
  }

  /// 環境が変わったあとの初回接続失敗の裁定。アダプタ起因の失敗は対象 CLI が利用可能になったときだけ解除し
  /// （ドラフトへ戻る）、依然利用できなければ最新の対象 CLI の診断へ差し替えて失敗を保つ。それ以外の失敗は
  /// 未明示 CLI が変わったときだけ解除する。
  static func resolveFreshFailure(
    updatedDraft: HarnessDraftConfig,
    environment: HarnessDraftEnvironment,
    defaultKindResult: Result<HarnessAgentKind, HarnessAdapterError>,
    currentFailure: HarnessConnectFailure?,
    kindChanged: Bool
  ) -> HarnessConnectFailure? {
    guard let currentFailure else { return nil }
    switch currentFailure {
    case .adapterNotInstalled, .adapterSetupRequired:
      if let kind = updatedDraft.kind {
        guard let status = environment.adapterStatuses[kind], !status.isAvailable else {
          return nil
        }
        return status.resolutionError.map(HarnessConnectFailure.from) ?? currentFailure
      }
      if case .failure(let error) = defaultKindResult {
        return .from(error)
      }
      return nil
    case .other:
      return kindChanged ? nil : currentFailure
    }
  }
}
