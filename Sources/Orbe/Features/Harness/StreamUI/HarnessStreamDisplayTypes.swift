import SwiftUI

/// UI 言語切替へ即時追従させるための遅延解決テキスト表現。
indirect enum HarnessDisplayText: Equatable, Sendable {
  case raw(String)
  case key(L10nKey)
  case formatString(L10nKey, String)
  case formatKey(L10nKey, L10nKey)
  case formatCount(L10nKey, Int)
  case plural(count: Int, one: L10nKey, other: L10nKey)
  case formatGroupProgress(L10nKey, String, Int, Int)
  case formatStrings(L10nKey, [String])
  case joined(separator: String, [HarnessDisplayText])
  case adapterError(HarnessAdapterError)
  /// 残り時間を描画時刻から求める文言（`format` は残り時間 1 つを受ける。`resetsAt` を過ぎていれば `elapsed`）。
  case remaining(resetsAt: Date, format: L10nKey, elapsed: HarnessDisplayText)
  /// 境界線の自動引き継ぎの理由行（回復までの残り時間を含みうる）。
  case handoffReason(HarnessHandoffReasonItem)

  func resolve(with localization: LocalizationStore) -> String {
    resolve(with: localization, now: Date())
  }

  func resolve(with localization: LocalizationStore, now: Date) -> String {
    switch self {
    case .raw(let text):
      text
    case .key(let key):
      localization.string(key)
    case .formatString(let key, let value):
      localization.format(key, value)
    case .formatKey(let key, let argKey):
      localization.format(key, localization.string(argKey))
    case .formatCount(let key, let count):
      localization.format(key, count)
    case .plural(let count, let one, let other):
      localization.plural(count, one: one, other: other)
    case .formatGroupProgress(let key, let group, let done, let total):
      localization.format(key, group, done, total)
    case .formatStrings(let key, let values):
      String(format: localization.string(key), arguments: values)
    case .joined(let separator, let parts):
      parts.map { $0.resolve(with: localization, now: now) }.filter { !$0.isEmpty }.joined(
        separator: separator)
    case .adapterError(let error):
      error.localizedMessage(localization.language)
    case .remaining(let resetsAt, let format, let elapsed):
      HarnessUsagePresentation.formatResetRemaining(resetsAt: resetsAt, now: now).map {
        localization.format(format, $0)
      } ?? elapsed.resolve(with: localization, now: now)
    case .handoffReason(let reason):
      reason.text(now: now, localization: localization)
    }
  }

  /// 描画時刻で文言が変わるか（残り時間を含むか）。
  var dependsOnTime: Bool {
    switch self {
    case .remaining: true
    case .joined(_, let parts): parts.contains(where: \.dependsOnTime)
    case .handoffReason(let reason): reason.resetAt != nil
    default: false
    }
  }
}

struct HarnessStreamSessionSummary: Identifiable, Equatable, Sendable {
  static let rootSessionId = "s1"

  let id: String
  let seq: Int
  let kind: HarnessAgentKind
  let parentId: String?
  let role: String?
  let roleSource: HarnessRoleSource?
  let model: String?
  let state: HarnessSessionState
  /// 回復待ちの写し（待っていなければ `nil`）。
  let recoveryWait: HarnessRecoveryWaitSnapshot?

  var isRoot: Bool { id == Self.rootSessionId }

  init(
    id: String,
    seq: Int,
    kind: HarnessAgentKind,
    parentId: String?,
    role: String?,
    roleSource: HarnessRoleSource?,
    model: String?,
    state: HarnessSessionState,
    recoveryWait: HarnessRecoveryWaitSnapshot? = nil
  ) {
    self.id = id
    self.seq = seq
    self.kind = kind
    self.parentId = parentId
    self.role = HarnessTextSanitizer.sanitizeOptionalTitle(role)
    self.roleSource = roleSource
    self.model = HarnessTextSanitizer.sanitizeOptionalTitle(model)
    self.state = state
    self.recoveryWait = recoveryWait
  }

  init(live snapshot: HarnessSessionSnapshot) {
    self.init(
      id: snapshot.id,
      seq: snapshot.seq,
      kind: snapshot.kind,
      parentId: snapshot.parentId,
      role: snapshot.role,
      roleSource: snapshot.roleSource,
      model: snapshot.model,
      state: snapshot.state,
      recoveryWait: snapshot.recoveryWait
    )
  }

  init(saved: HarnessSavedSession) {
    self.init(
      id: saved.id,
      seq: saved.seq,
      kind: saved.kind,
      parentId: saved.parentId,
      role: saved.role,
      roleSource: saved.roleSource,
      model: saved.model,
      state: .idle
    )
  }

  init(frozen: HarnessFrozenSession) {
    self.init(
      id: frozen.id,
      seq: frozen.seq,
      kind: frozen.kind,
      parentId: frozen.parentId,
      role: frozen.role,
      roleSource: frozen.roleSource,
      model: frozen.model,
      state: .idle
    )
  }
}

enum HarnessStatePanelKind: Equatable {
  case dormant
  case fatal(reason: String)
  case unavailable(HarnessTabUnavailableReason)
}

/// パンくずの 1 ノード。
struct HarnessBreadcrumbCrumb: Identifiable, Equatable {
  let id: String
  let targetSessionId: String?
  let label: HarnessDisplayText
  /// 会話内の非ルートセッション間で表示名が重複するときだけ添える識別用 ID。
  let disambiguationId: String?
  /// 現在ノードだけに添えるモデルと CLI。
  let modelPair: HarnessModelPairParts?
  let isCurrent: Bool

  init(
    id: String,
    targetSessionId: String?,
    label: HarnessDisplayText,
    disambiguationId: String? = nil,
    modelPair: HarnessModelPairParts?,
    isCurrent: Bool
  ) {
    self.id = id
    self.targetSessionId = targetSessionId
    self.label = label
    self.disambiguationId = disambiguationId
    self.modelPair = modelPair
    self.isCurrent = isCurrent
  }
}

struct HarnessDiffStats: Equatable, Sendable {
  let added: Int
  let removed: Int
}

/// 適用済みの差分の原本。`path` は記録済みのパス。
struct HarnessDiffSource: Equatable, Sendable {
  let path: String
  let newText: String
}

struct HarnessStreamLogItem: Identifiable, Equatable {
  enum DotKind: Equatable {
    case chevron
    case waiting
    case done
    case idle
    case failure
    case warning
  }

  enum BodyBlock: Equatable {
    case prose(String)
    case code(String)
    /// `source` は適用済みの差分の原本。`nil` は未適用。
    case diff(path: String, result: HarnessDiffResult, source: HarnessDiffSource?)
    case detailLine(HarnessDisplayText)
    case sessionLink(sessionId: String, label: HarnessDisplayText)
  }

  let id: String
  let dot: DotKind
  let verb: HarnessDisplayText
  let main: HarnessDisplayText
  /// `main` の後ろに添えるモデルと CLI（`Agent` 起動行）。
  let modelPair: HarnessModelPairParts?
  let diffStats: HarnessDiffStats?
  let note: HarnessDisplayText?
  let openSessionId: String?
  /// 題名から読んだファイル。実在するとは限らない。
  let fileReference: HarnessLocalPathReference?
  let isWarningEmphasis: Bool
  let bodyBlocks: [BodyBlock]

  var isExpandable: Bool { !bodyBlocks.isEmpty }

  /// 同じ内容で ID だけを差し替えた複製（作業グループ内のステップ ID 採番用）。
  func withId(_ newId: String) -> HarnessStreamLogItem {
    HarnessStreamLogItem(
      id: newId, dot: dot, verb: verb, main: main, modelPair: modelPair, diffStats: diffStats,
      note: note, openSessionId: openSessionId, fileReference: fileReference,
      isWarningEmphasis: isWarningEmphasis, bodyBlocks: bodyBlocks)
  }
}

/// 完了ターンの着地メタの部品（表示文字列は無害化済み）。
struct HarnessTurnMetaDisplay: Equatable {
  let modelPair: HarnessModelPairParts?
  /// CLI 不明でモデルだけ記録されていたときのモデル名。
  let modelOnly: String?
  let duration: String?
}

struct HarnessStreamItem: Identifiable, Equatable {
  enum Kind: Equatable {
    case userTurn(skill: String?, text: String)
    /// `copySource` は確定した回答の原文。進行中の回答では `nil`。
    case assistantMessage(blocks: [HarnessMarkdownBlock], copySource: String?)
    case log(HarnessStreamLogItem)
    case workGroup(HarnessWorkGroup)
    /// 着地完了ターン末尾の静かな 1 行メタ（`<model> (<cli>) · <所要時間>`）。
    case turnMeta(HarnessTurnMetaDisplay)
    /// 別 CLI へのセッション内ハンドオフの境界線（開くと引き継ぎ要約）。
    case parentHandoff(HarnessParentHandoffItem)
  }

  let id: String
  let turnIndex: Int?
  let isTurnAnchor: Bool
  let kind: Kind

  /// 発話カードに出る、スキル名と本文をつないだ文字列。
  static func userTurnText(skill: String?, text: String) -> String {
    [skill, text.isEmpty ? nil : text].compactMap(\.self).joined(separator: " ")
  }
}

struct HarnessScrollRequest: Equatable {
  /// 移動の起点。自動追従は手動スクロール中に行わず、利用者の明示操作による移動は慣性減速中でも行う。
  enum Origin: Equatable {
    case autoFollow
    case userJump
    /// 現在の検索の一致が見えるまで移動する。
    case searchMatch
  }

  let targetId: String
  let anchor: UnitPoint
  let animated: Bool
  let origin: Origin
  let serial: UInt64

  /// 末尾への即時移動か。Reduce Motion ではアニメーション付きの要求でも即時に移動する。
  func movesImmediatelyToBottom(reduceMotion: Bool) -> Bool {
    targetId == HarnessSessionStreamView.bottomAnchorId && (!animated || reduceMotion)
  }
}

struct HarnessLayoutSettleRequest: Equatable {
  enum Kind: Equatable {
    case expand
    case collapse
  }

  let kind: Kind
  let serial: UInt64
}

struct HarnessInquiryFocusRequest: Equatable {
  let sessionId: String
  let serial: UInt64
}

struct HarnessSessionViewState {
  var expandedOverrides: [String: Bool] = [:]
  var scrollRequest: HarnessScrollRequest?
  var layoutSettleRequest: HarnessLayoutSettleRequest?
}

/// 1 セッション描画ビュー（`HarnessSessionStreamView`）へ渡す自己完結データ束。
struct HarnessSessionStreamData {
  let sessionId: String
  let items: [HarnessStreamItem]
  /// 表示項目が無いときに空状態の案内を出すか。
  let showsEmptyPlaceholder: Bool
  /// 生成中キャレットを付ける進行中回答の ID（表示中セッションが回答を生成中のときだけ非 `nil`）。
  let streamingCaretItemId: String?
  /// 固定時刻プレビュー（キャレット点滅・着地ハイライトの時間変化を静止描画する）か。
  let isStaticPreview: Bool
  /// コードブロック構文ハイライトの非観測ストア（タブ単位で所有）。
  let highlightStore: HarnessCodeHighlightStore
  let fileLinks: HarnessFileLinkContext
  /// 発話カードの着地ハイライトだけを末端で購読するための参照。
  let turnSpine: HarnessTurnSpineModel
  /// 一致の色を末端で購読するための参照。
  let search: HarnessStreamSearchModel
  let scrollRequest: HarnessScrollRequest?
  /// 明示的なログ・作業まとめ行の展開・折りたたみ直後の下端判定を次描画で確定するための消費型要求。
  let layoutSettleRequest: HarnessLayoutSettleRequest?
  let isLogExpanded: (String) -> Bool
  let canAutoFollowBottom: () -> Bool
  let onToggleLog: (String) -> Void
  let onOpenSession: (String) -> Void
  let onItemVisibilityChange: (String, Bool) -> Void
  let onUserScrollStart: () -> Void
  let onBottomPinChange: (Bool) -> Void
  /// 実測の下端到達状態（初回を含む）。
  let onNearBottomChange: (Bool) -> Void
  let onLayoutSettled: (UInt64, Bool?) -> Void
  let onConsumeScrollRequest: (UInt64) -> Void
}

/// 進行中 1 行の連結名・ジャンプ先表記に必要な最小のセッション参照。
struct HarnessLiveSessionRef: Identifiable, Equatable, Sendable {
  let id: String
  let isRoot: Bool
  let role: String?

  init(id: String, isRoot: Bool, role: String?) {
    self.id = id
    self.isRoot = isRoot
    self.role = role
  }

  init(_ session: HarnessStreamSessionSummary) {
    self.id = session.id
    self.isRoot = session.isRoot
    self.role = session.role
  }
}

struct HarnessStreamLiveActivity: Equatable, Sendable {
  enum Mode: Equatable, Sendable {
    case hidden
    case active(
      phase: HarnessLivePhase,
      tool: HarnessLiveToolDetail?,
      thoughtExcerpt: String?,
      startedAt: Date?
    )
    case waitingChildren(children: [HarnessLiveSessionRef], startedAt: Date?)
    case backgroundWorking(sessions: [HarnessLiveSessionRef], startedAt: Date?)
  }

  let mode: Mode
  let displayedPhase: HarnessLivePhase

  static let hidden = Self(mode: .hidden, displayedPhase: .idle)

  /// ストリーム末尾の独立進行中 1 行を表示するモードか（閲覧中セッションが能動稼働または子待ち）。
  var showsInline: Bool {
    switch mode {
    case .active, .waitingChildren: true
    case .hidden, .backgroundWorking: false
    }
  }

  /// 非稼働セッション閲覧中に別セッションが裏稼働しているか。
  var isBackgroundWorking: Bool {
    if case .backgroundWorking = mode { return true }
    return false
  }

  var isDisplayedStreaming: Bool { displayedPhase == .streaming }
}
