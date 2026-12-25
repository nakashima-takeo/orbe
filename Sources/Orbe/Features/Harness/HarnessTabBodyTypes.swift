import Foundation

extension HarnessTabBody {
  enum Change {
    /// 結合状態の変化。初回接続の失敗・中断で出どころへ戻す未送信の初回入力を同じ通知で運ぶ。
    case bodyChanged(recoveredUnsentFirstInput: HarnessHumanInput? = nil)
    case hubEvent(HarnessHubEvent)
  }

  struct ProjectionChange {
    let previousState: String?
    let current: TabAgentStatus?
  }
}

enum HarnessTabUnavailableReason: Equatable {
  case databaseUnavailable(String)
  case corruptConversation
  case loadFailed(String)
}

/// 0 ターン目ドラフトで選ぶ接続構成（CLI・モデル・承認ポリシー）。
/// 不変条件: `kind == nil` ⇒ `model == nil` かつ `!selectionIsFixed`。`model` は空文字を持たない。
struct HarnessDraftConfig: Equatable, Sendable {
  /// 選択中の CLI 種別。`nil` は全 CLI が未導入の未解決状態。
  private(set) var kind: HarnessAgentKind?
  /// 選択中のモデル ID。`nil` は CLI の既定モデル。
  private(set) var model: String?
  /// CLI とモデルを固定した選択か。`false` は自動で決めた初期値で、使える CLI が変わると選び直す。
  private(set) var selectionIsFixed: Bool
  private(set) var approvalPolicy: HarnessApprovalPolicy
  /// 利用者が承認ポリシーを明示的に変更したか。
  private(set) var approvalPolicyIsExplicit: Bool

  init(
    kind: HarnessAgentKind? = nil,
    model: String? = nil,
    selectionIsFixed: Bool = false,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    approvalPolicyIsExplicit: Bool = false
  ) {
    self.kind = kind
    self.model = kind != nil ? Self.normalized(model) : nil
    self.selectionIsFixed = kind != nil && selectionIsFixed
    self.approvalPolicy = approvalPolicy
    self.approvalPolicyIsExplicit = approvalPolicyIsExplicit
  }

  /// CLI とモデルを選ぶ（`model` が `nil` か空文字なら CLI の既定モデル）。
  mutating func select(kind nextKind: HarnessAgentKind, model nextModel: String?) {
    kind = nextKind
    model = Self.normalized(nextModel)
    selectionIsFixed = true
  }

  /// いまの CLI とモデルの選択を固定する（CLI が未解決なら何もしない）。
  mutating func fixSelection() {
    selectionIsFixed = kind != nil
  }

  mutating func selectApprovalPolicy(_ policy: HarnessApprovalPolicy) {
    approvalPolicy = policy
    approvalPolicyIsExplicit = true
  }

  /// 自動で決めた初期値を、新規タブの初期選択 `initial` で選び直す（固定した選択は変えない）。戻り値は CLI が
  /// 変わったか。
  @discardableResult
  mutating func reselect(from initial: HarnessDraftConfig) -> Bool {
    guard !selectionIsFixed else { return false }
    let kindChanged = kind != initial.kind
    kind = initial.kind
    model = initial.model
    selectionIsFixed = initial.selectionIsFixed
    return kindChanged
  }

  /// 未解決の CLI を、新規タブの初期選択 `initial` で補う（解決済みなら何もしない）。戻り値は CLI を補ったか。
  @discardableResult
  mutating func fillUnresolvedKind(from initial: HarnessDraftConfig) -> Bool {
    kind == nil && reselect(from: initial)
  }

  /// 利用者が明示していない承認ポリシーを設定値へ追従させる。
  mutating func applyImplicitApprovalPolicy(_ policy: HarnessApprovalPolicy) {
    guard !approvalPolicyIsExplicit else { return }
    approvalPolicy = policy
  }

  private static func normalized(_ model: String?) -> String? {
    guard let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    return trimmed
  }
}

/// 初回接続で実際に起動する CLI とモデル（起動時解決でフォールバックした先を含む。ドラフトの選択とは独立に持つ）。
struct HarnessConnectTarget: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
}

/// ドラフトが参照する環境のコピー（3 CLI のアダプタ診断）。
struct HarnessDraftEnvironment: Equatable, Sendable {
  let adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]

  static let empty = Self(adapterStatuses: [:])
}

enum HarnessConnectFailure: Equatable, Sendable {
  case adapterNotInstalled(HarnessAgentKind?)
  case adapterSetupRequired(HarnessAdapterError)
  /// 全体の優先順が 1 件以上あり、すべての候補が使えない（接続を開始せずドラフトを保つ）。
  case allFallbackCandidatesUnavailable(earliestRecoveryAt: Date?, hasAdapterProblemOnly: Bool)
  case folderMissing(String)
  case other(String)

  /// 失敗が指す CLI。失敗が解消したかの判定に使う。
  var focusKind: HarnessAgentKind? {
    switch self {
    case .adapterNotInstalled(let kind): kind
    case .adapterSetupRequired(let error): error.focusKind
    case .allFallbackCandidatesUnavailable, .folderMissing, .other: nil
    }
  }

  /// アダプタ起因の失敗を構造化エラーとして返す（それ以外は `nil`）。
  var adapterError: HarnessAdapterError? {
    switch self {
    case .adapterNotInstalled(let kind):
      kind.map(HarnessAdapterError.adapterNotInstalled) ?? .noAdapterInstalled
    case .adapterSetupRequired(let error):
      error
    case .allFallbackCandidatesUnavailable, .folderMissing, .other:
      nil
    }
  }

  func localizedMessage(_ language: Language) -> String {
    if let adapterError { return adapterError.localizedMessage(language) }
    switch self {
    case .allFallbackCandidatesUnavailable(_, let hasAdapterProblemOnly):
      return L10n.string(
        hasAdapterProblemOnly ? .harnessBannerFallbackAdapterOnly : .harnessBannerFallbackExhausted,
        language)
    case .folderMissing(let folder):
      return HarnessHubError.folderMissing(folder).localizedDescription
    case .other(let message):
      return message
    case .adapterNotInstalled, .adapterSetupRequired:
      return ""
    }
  }

  /// 全候補不可の失敗を、起動時解決の結果から組み立てる。
  static func allFallbackCandidatesUnavailable(_ resolution: HarnessChainResolution) -> Self {
    .allFallbackCandidatesUnavailable(
      earliestRecoveryAt: resolution.earliestRecoveryAt,
      hasAdapterProblemOnly: resolution.hasAdapterProblemOnly)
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
    if case HarnessHubError.folderMissing(let folder) = error { return .folderMissing(folder) }
    let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    return .other(
      HarnessTextSanitizer.sanitizeErrorMessage(detail, fallback: "接続に失敗しました。"))
  }
}

enum HarnessTabBinding {
  case dormant
  case saved(HarnessSavedConversation, failure: HarnessConnectFailure? = nil)
  /// ジョブの実行が使っている会話。実行が終わるまで、タブからはつながない。
  case awaitingJob(HarnessSavedConversation)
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
