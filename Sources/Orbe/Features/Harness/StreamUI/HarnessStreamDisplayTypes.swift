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
  let id: String
  let seq: Int
  let kind: HarnessAgentKind
  let parentId: String?
  let role: String?
  let roleSource: HarnessRoleSource?
  let model: String?
  let state: HarnessSessionState
  let isConnected: Bool
  /// 回復待ちの写し（待っていなければ `nil`）。
  let recoveryWait: HarnessRecoveryWaitSnapshot?

  var isSuspended: Bool {
    HarnessSessionPresentation.isSuspended(state: state, isConnected: isConnected)
  }

  init(
    id: String,
    seq: Int,
    kind: HarnessAgentKind,
    parentId: String?,
    role: String?,
    roleSource: HarnessRoleSource?,
    model: String?,
    state: HarnessSessionState,
    isConnected: Bool,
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
    self.isConnected = isConnected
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
      isConnected: snapshot.isConnected,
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
      state: .idle,
      isConnected: false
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
      state: .idle,
      isConnected: false
    )
  }
}

enum HarnessStatePanelKind: Equatable {
  case dormant
  case fatal(reason: String)
  case unavailable(HarnessTabUnavailableReason)
}

struct HarnessSessionMeta: Equatable {
  let sessionId: String
  let role: String?
  let kind: HarnessAgentKind
  let model: String?
  let repoName: String
}

/// パンくずの 1 ノード。状態（`state`）と休止（`isSuspended`）は直交 2 軸として保持する。
struct HarnessBreadcrumbCrumb: Identifiable, Equatable {
  let id: String
  let targetSessionId: String?
  let label: HarnessDisplayText
  /// 現在ノードだけに添えるモデルと CLI。
  let modelPair: HarnessModelPairParts?
  let state: HarnessSessionState
  let isSuspended: Bool
  let isCurrent: Bool
}

struct HarnessDiffStats: Equatable, Sendable {
  let added: Int
  let removed: Int
}

struct HarnessStreamLogItem: Identifiable, Equatable {
  enum DotKind: Equatable {
    case chevron
    case working
    case waiting
    case done
    case idle
    case failure
    case warning
  }

  enum BodyBlock: Equatable {
    case prose(String)
    case code(String)
    case diff(path: String, result: HarnessDiffResult, allowsEditorInspect: Bool)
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
  let isWarningEmphasis: Bool
  let bodyBlocks: [BodyBlock]

  var isExpandable: Bool { !bodyBlocks.isEmpty }

  /// 同じ内容で ID だけを差し替えた複製（作業グループ内のステップ ID 採番用）。
  func withId(_ newId: String) -> HarnessStreamLogItem {
    HarnessStreamLogItem(
      id: newId, dot: dot, verb: verb, main: main, modelPair: modelPair, diffStats: diffStats,
      note: note, openSessionId: openSessionId, isWarningEmphasis: isWarningEmphasis,
      bodyBlocks: bodyBlocks)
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
    case assistantMessage(blocks: [HarnessMarkdownBlock])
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
}

struct HarnessScrollRequest: Equatable {
  let targetId: String
  let anchor: UnitPoint
  let animated: Bool
  let serial: UInt64
}

struct HarnessInquiryFocusRequest: Equatable {
  let sessionId: String
  let serial: UInt64
}

struct HarnessSessionViewState {
  var expandedOverrides: [String: Bool] = [:]
  var scrollRequest: HarnessScrollRequest?
}

/// 1 セッション描画ビュー（`HarnessSessionStreamView`）へ渡す自己完結データ束。
struct HarnessSessionStreamData {
  let sessionId: String
  let meta: HarnessSessionMeta?
  let items: [HarnessStreamItem]
  /// 表示項目が無いときに空状態の案内を出すか。
  let showsEmptyPlaceholder: Bool
  /// 生成中キャレットを付ける進行中回答の ID（表示中セッションが回答を生成中のときだけ非 `nil`）。
  let streamingCaretItemId: String?
  /// 固定時刻プレビュー（点滅・光流などの時間変化を静止描画する）か。
  let isStaticPreview: Bool
  /// コードブロック構文ハイライトの非観測ストア（タブ単位で所有）。
  let highlightStore: HarnessCodeHighlightStore
  /// 発話カードの着地ハイライトだけを末端で購読するための参照。
  let turnSpine: HarnessTurnSpineModel
  let scrollRequest: HarnessScrollRequest?
  let isLogExpanded: (String) -> Bool
  let onToggleLog: (String) -> Void
  let onOpenSession: (String) -> Void
  let onItemVisibilityChange: (String, Bool) -> Void
  let onUserScrollStart: () -> Void
  let onBottomPinChange: (Bool) -> Void
  /// 実測の下端到達状態（初回を含む）。
  let onNearBottomChange: (Bool) -> Void
  let onConsumeScrollRequest: (UInt64) -> Void
}

struct HarnessLiveSessionChip: Identifiable, Equatable, Sendable {
  let id: String
  let parentId: String?
  let role: String?
  let kind: HarnessAgentKind
  let model: String?
  let state: HarnessSessionState
  let phase: HarnessLivePhase
  let tool: HarnessLiveToolDetail?
  let turnStartedAt: Date?
  let isConnected: Bool

  var isRoot: Bool { parentId == nil }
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
    case waitingChildren(children: [HarnessLiveSessionChip], startedAt: Date?)
    case backgroundWorking(sessions: [HarnessLiveSessionChip], startedAt: Date?)
  }

  let mode: Mode
  let displayedPhase: HarnessLivePhase
  let backgroundWorkingSessions: [HarnessLiveSessionChip]

  static let hidden = Self(mode: .hidden, displayedPhase: .idle, backgroundWorkingSessions: [])

  var showsStrip: Bool { mode != .hidden }
  var isDisplayedStreaming: Bool { displayedPhase == .streaming }
  var startedAt: Date? {
    switch mode {
    case .hidden: nil
    case .active(_, _, _, let startedAt): startedAt
    case .waitingChildren(_, let startedAt): startedAt
    case .backgroundWorking(_, let startedAt): startedAt
    }
  }
}
