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
  case joined(separator: String, [HarnessDisplayText])
  case adapterError(HarnessAdapterError)

  func resolve(with localization: LocalizationStore) -> String {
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
    case .joined(let separator, let parts):
      parts.map { $0.resolve(with: localization) }.filter { !$0.isEmpty }.joined(
        separator: separator)
    case .adapterError(let error):
      error.localizedMessage(localization.language)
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
    isConnected: Bool
  ) {
    self.id = id
    self.seq = seq
    self.kind = kind
    self.parentId = parentId
    self.role = role
    self.roleSource = roleSource
    self.model = HarnessTextSanitizer.sanitizeOptionalTitle(model)
    self.state = state
    self.isConnected = isConnected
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
      isConnected: snapshot.isConnected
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

struct HarnessStreamBanner: Equatable {
  enum Tone: Equatable {
    case neutral
    case warning
    case danger
  }

  /// 主・副テキストボタンのアクション。
  enum Action: Equatable {
    case configureAdapter(HarnessAgentKind?)
    case retryConnect
    case retryFreshSubmit
    case openModelPalette
    /// モデルポップオーバーを開く（全候補不可で、別のモデルを選び直すとき）。
    case selectModel
    case openUsagePopover
    case reconnect
  }

  /// 右端の閉じるボタンのアクション。
  enum DismissAction: Equatable {
    case dismissTransientError
    case returnToDraft
  }

  /// 回復までの残り時間を添えた文言。残り時間は描画時刻から求め直す。
  struct Countdown: Equatable {
    let resetsAt: Date
    /// 残り時間 1 つを受ける書式。
    let format: L10nKey
  }

  let tone: Tone
  let isConnecting: Bool
  /// 文言（`countdown` があれば、残り時間が無いときだけ使う）。
  let message: HarnessDisplayText
  let countdown: Countdown?
  let primaryAction: Action?
  let secondaryAction: Action?
  let dismissAction: DismissAction?

  init(
    tone: Tone,
    isConnecting: Bool,
    message: HarnessDisplayText,
    countdown: Countdown? = nil,
    primaryAction: Action?,
    secondaryAction: Action?,
    dismissAction: DismissAction? = nil
  ) {
    self.tone = tone
    self.isConnecting = isConnecting
    self.message = message
    self.countdown = countdown
    self.primaryAction = primaryAction
    self.secondaryAction = secondaryAction
    self.dismissAction = dismissAction
  }

  /// `now` 時点の文言（回復時刻を過ぎていれば残り時間を添えない）。
  func text(at now: Date, localization: LocalizationStore) -> String {
    if let countdown,
      let remaining = HarnessUsagePresentation.formatResetRemaining(
        resetsAt: countdown.resetsAt, now: now)
    {
      return localization.format(countdown.format, remaining)
    }
    return message.resolve(with: localization)
  }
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
    case assistantMessage(blocks: [PrCommentBlock])
    case log(HarnessStreamLogItem)
    case workGroup(HarnessWorkGroup)
    /// 着地完了ターン末尾の静かな 1 行メタ（`<model> (<cli>) · <所要時間>`）。
    case turnMeta(HarnessTurnMetaDisplay)
    /// 別 CLI への親ハンドオフの境界線（開くと引き継ぎ要約）。
    case parentHandoff(HarnessParentHandoffItem)
  }

  let id: String
  let turnIndex: Int?
  let isTurnAnchor: Bool
  let kind: Kind
}

/// 親ハンドオフで引き継いだ、続きを開ける子セッション。
struct HarnessParentHandoffChildItem: Identifiable, Equatable, Sendable {
  let id: String
  let role: String
  let modelPair: HarnessModelPairParts
  /// 会話内に残っていて開けるか。
  let canOpen: Bool
}

/// 親ハンドオフの境界線（`<旧モデル (CLI)> → <新モデル (CLI)>`）と引き継ぎ要約。表示文字列は無害化済み。
struct HarnessParentHandoffItem: Identifiable, Equatable, Sendable {
  let id: String
  let fromPair: HarnessModelPairParts
  let toPair: HarnessModelPairParts
  let recentTurnCount: Int
  let changedFiles: [HarnessHandoffChangedFile]
  let totalChangedFileCount: Int
  let resumableChildren: [HarnessParentHandoffChildItem]
  let totalResumableChildCount: Int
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
