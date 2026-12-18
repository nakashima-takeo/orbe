import Foundation

enum HarnessTabUnavailableReason: Equatable {
  case databaseUnavailable(String)
  case corruptConversation
  case loadFailed(String)
}

/// 設定・アダプタ変更などで未明示項目を更新するときの指定（`.unchanged` は据え置き）。
enum HarnessImplicitUpdate<Value> {
  case unchanged
  case set(Value)
}

/// 0 ターン目ドラフトで選ぶ接続構成（CLI・モデル・承認ポリシーと、それぞれを利用者が明示したか）。
/// 不変条件:
/// 1. `explicitModel != nil` ⇒ `kind != nil && kindIsExplicit && !explicitModel.isEmpty`
/// 2. `kind == nil` ⇒ `!kindIsExplicit && explicitModel == nil`
/// 3. `kind` が変わるときは必ず `explicitModel = nil`
struct HarnessDraftConfig: Equatable, Sendable {
  /// 選択中の CLI 種別。`nil` は全 CLI 利用不可かつ既定 CLI 未設定の未解決状態。
  private(set) var kind: HarnessAgentKind?
  /// 利用者が CLI を明示的に選んだか（3 CLI 溝切替・モデルポップオーバー・`/model <id>`）。
  private(set) var kindIsExplicit: Bool
  /// 利用者が明示指定したモデル ID。`nil` は設定の CLI 別既定モデルに従う。
  private(set) var explicitModel: String?
  private(set) var approvalPolicy: HarnessApprovalPolicy
  /// 利用者が承認ポリシーを明示的に変更したか。
  private(set) var approvalPolicyIsExplicit: Bool

  var modelIsExplicit: Bool { explicitModel != nil }

  init(
    kind: HarnessAgentKind? = nil,
    kindIsExplicit: Bool = false,
    explicitModel: String? = nil,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    approvalPolicyIsExplicit: Bool = false
  ) {
    self.kind = kind
    let trimmedModel = explicitModel?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let trimmedModel, !trimmedModel.isEmpty, kind != nil {
      self.explicitModel = trimmedModel
      self.kindIsExplicit = true
    } else {
      self.explicitModel = nil
      self.kindIsExplicit = kind != nil ? kindIsExplicit : false
    }
    self.approvalPolicy = approvalPolicy
    self.approvalPolicyIsExplicit = approvalPolicyIsExplicit
  }

  /// 3 CLI 溝切替からの CLI 選択。同じ CLI の再選択は明示モデルを保ち、別 CLI への切替では必ず消す。
  mutating func selectCLI(_ next: HarnessAgentKind) {
    if kind != next {
      explicitModel = nil
    }
    kind = next
    kindIsExplicit = true
  }

  /// モデルポップオーバーまたは `/model <id>` からの明示モデル指定。空文字は既定モデル選択として扱う。
  mutating func selectExplicitModel(_ modelId: String, for targetKind: HarnessAgentKind) {
    let trimmed = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      selectDefaultModel(for: targetKind)
      return
    }
    kind = targetKind
    kindIsExplicit = true
    explicitModel = trimmed
  }

  /// モデルポップオーバーからの CLI 既定モデル選択。
  mutating func selectDefaultModel(for targetKind: HarnessAgentKind) {
    kind = targetKind
    kindIsExplicit = true
    explicitModel = nil
  }

  mutating func selectApprovalPolicy(_ policy: HarnessApprovalPolicy) {
    approvalPolicy = policy
    approvalPolicyIsExplicit = true
  }

  /// 設定・アダプタ変更や接続開始時の解決による未明示項目の追従更新（明示済みの項目は上書きしない）。
  /// 戻り値は未明示の `kind` が変わったか。
  @discardableResult
  mutating func applyImplicit(
    resolvedKind: HarnessImplicitUpdate<HarnessAgentKind?> = .unchanged,
    approvalPolicy nextPolicy: HarnessImplicitUpdate<HarnessApprovalPolicy> = .unchanged
  ) -> Bool {
    var kindChanged = false
    if case .set(let nextKind) = resolvedKind, !kindIsExplicit, kind != nextKind {
      kind = nextKind
      explicitModel = nil
      kindChanged = true
    }
    if case .set(let policy) = nextPolicy, !approvalPolicyIsExplicit {
      approvalPolicy = policy
    }
    return kindChanged
  }

  func effectiveModel(defaultModels: [HarnessAgentKind: String]) -> String? {
    explicitModel ?? kind.flatMap { defaultModels[$0] }
  }
}

/// ドラフトが参照する環境の写し（CLI 別既定モデルと 3 CLI のアダプタ診断）。
struct HarnessDraftEnvironment: Equatable, Sendable {
  let defaultModels: [HarnessAgentKind: String]
  let adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]

  static let empty = Self(defaultModels: [:], adapterStatuses: [:])
}

enum HarnessConnectFailure: Equatable, Sendable {
  case adapterNotInstalled(HarnessAgentKind?)
  case adapterSetupRequired(HarnessAdapterError)
  case other(String)

  /// 「ACP アダプタを設定」遷移時のフォーカス先 CLI。
  var focusKind: HarnessAgentKind? {
    switch self {
    case .adapterNotInstalled(let kind): kind
    case .adapterSetupRequired(let error): error.focusKind
    case .other: nil
    }
  }

  /// アダプタ起因の失敗を構造化エラーとして返す（`.other` は `nil`）。
  var adapterError: HarnessAdapterError? {
    switch self {
    case .adapterNotInstalled(let kind):
      kind.map(HarnessAdapterError.adapterNotInstalled) ?? .noAdapterInstalled
    case .adapterSetupRequired(let error):
      error
    case .other:
      nil
    }
  }

  func localizedMessage(_ language: Language) -> String {
    if let adapterError { return adapterError.localizedMessage(language) }
    if case .other(let message) = self { return message }
    return ""
  }

  var localizedMessage: String { localizedMessage(.ja) }

  static func from(_ error: Error) -> Self {
    if let adapterError = error as? HarnessAdapterError {
      switch adapterError {
      case .adapterNotInstalled(let kind):
        return .adapterNotInstalled(kind)
      case .noAdapterInstalled:
        return .adapterNotInstalled(nil)
      case .invalidCustomCommand, .corruptManagedAdapter, .missingNodeRuntime, .unsafeManagedPath:
        return .adapterSetupRequired(adapterError)
      default:
        break
      }
    }
    let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    return .other(
      HarnessTextSanitizer.sanitizeErrorMessage(detail, fallback: "接続に失敗しました。"))
  }
}

enum HarnessTabBinding {
  case dormant
  case saved(HarnessSavedConversation, failure: HarnessConnectFailure? = nil)
  /// 未保存の新規会話。0 ターン目ドラフトの構成・環境と、初回接続の失敗を持つ。
  case fresh(
    draft: HarnessDraftConfig = HarnessDraftConfig(),
    environment: HarnessDraftEnvironment = .empty,
    failure: HarnessConnectFailure? = nil
  )
  case live(HarnessHub)
  case failed(String, snapshot: HarnessConversationSnapshot? = nil)
  case unavailable(HarnessTabUnavailableReason)
}

/// 致命終了直前に切り離し対象ハブから採取する読み取り専用の確定履歴スナップショット。
struct HarnessConversationSnapshot: Equatable, Sendable {
  let cwd: String
  let approvalPolicy: HarnessApprovalPolicy
  let sessions: [HarnessFrozenSession]

  init(
    cwd: String,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    sessions: [HarnessFrozenSession]
  ) {
    self.cwd = cwd
    self.approvalPolicy = approvalPolicy
    self.sessions = sessions
  }
}

struct HarnessFrozenSession: Equatable, Sendable {
  let id: String
  let seq: Int
  let kind: HarnessAgentKind
  let parentId: String?
  let role: String?
  let roleSource: HarnessRoleSource?
  let model: String?
  let entries: [HarnessEntry]
}
