import SwiftUI

/// セッション状態（全 11 状態）のグリフ・状態ピル・休止判定・短縮表示名を 1 箇所で解決する表示ヘルパ。
/// パンくず・`sessions` パレット・並列子チップ・確認カードの発生元／裏稼働リンクが共有する。
enum HarnessSessionPresentation {
  /// 実行プロセスが未接続かつ能動実行（接続・作業・回復待ち）以外の休止状態か。
  static func isSuspended(state: HarnessSessionState, isConnected: Bool) -> Bool {
    !isConnected && !state.isActiveExecution
  }

  /// 状態ピルの文言と色調。
  struct StatePill: Equatable {
    let label: L10nKey
    let foreground: Color
    let background: Color
  }

  /// 状態軸の文言。`.idle` は状態ピルを持たない（休止軸のみで表す）。
  static func stateLabelKey(_ state: HarnessSessionState) -> L10nKey? {
    switch state {
    case .connecting: .harnessSessionStateConnecting
    case .working: .harnessSessionStateWorking
    case .waitingRecovery: .harnessSessionStateWaitingRecovery
    case .waitingChild: .harnessSessionStateWaitingChild
    case .waitingParent: .harnessSessionStateWaitingParent
    case .permission: .harnessSessionStatePermission
    case .waitingUser: .harnessSessionStateWaitingUser
    case .done: .harnessSessionStateDone
    case .failed: .harnessSessionStateFailed
    case .cancelled: .harnessSessionStateCancelled
    case .idle: nil
    }
  }

  static func statePill(for state: HarnessSessionState) -> StatePill? {
    guard let label = stateLabelKey(state) else { return nil }
    switch state {
    case .connecting, .working, .waitingRecovery, .waitingChild, .waitingParent:
      return StatePill(
        label: label, foreground: Color.theme.stateWorking, background: Color.theme.tintWorking)
    case .permission, .waitingUser:
      return StatePill(
        label: label, foreground: Color.theme.stateWaiting, background: Color.theme.tintWaiting)
    case .done:
      return StatePill(
        label: label, foreground: Color.theme.textMuted, background: Color.theme.bgSunken)
    case .failed:
      return StatePill(
        label: label, foreground: Color.theme.danger, background: Color.theme.tintRed)
    case .cancelled:
      return StatePill(
        label: label, foreground: Color.theme.conflict,
        background: Color.theme.harnessBannerWarningBg)
    case .idle:
      return nil
    }
  }

  /// セッションの短縮表示名。親は「親」、子は無害化済みの役割名、役割が無ければ ID。
  static func shortName(
    id: String,
    isRoot: Bool,
    role: String?,
    localization: LocalizationStore
  ) -> String {
    if isRoot { return localization.string(.harnessBreadcrumbRootLabel) }
    if let role = HarnessTextSanitizer.sanitizeOptionalTitle(role), !role.isEmpty {
      return role
    }
    return id
  }
}

/// `gpt-5.4 (codex)` 表記の部品（ハーネス画面でモデルと CLI を並べる全箇所で共有する）。
struct HarnessModelPairParts: Equatable, Sendable {
  /// 無害化して `<cli>-` 接頭辞を除いたモデル名（未設定は `nil`）。
  let model: String?
  let cli: String

  /// モデル ID が `<cli>-` で始まる（大文字小文字無視）とき、除去後が空でなければ接頭辞を除く。
  /// モデル未設定時は `unsetLabel` をモデル名の位置に置く（無ければ CLI 名だけ）。
  static func modelPair(
    kind: HarnessAgentKind,
    model: String?,
    unsetLabel: String? = nil
  ) -> HarnessModelPairParts {
    guard let safe = HarnessTextSanitizer.sanitizeOptionalTitle(model), !safe.isEmpty else {
      return HarnessModelPairParts(model: unsetLabel, cli: kind.rawValue)
    }
    let prefix = "\(kind.rawValue)-"
    var short = safe
    if safe.lowercased().hasPrefix(prefix) {
      let rest = String(safe.dropFirst(prefix.count))
      if !rest.isEmpty { short = rest }
    }
    return HarnessModelPairParts(model: short, cli: kind.rawValue)
  }

  var plainText: String {
    guard let model, !model.isEmpty else { return cli }
    return "\(model) (\(cli))"
  }

  /// 狭い 1 行（作業ステップ行・ハンドオフ境界ピル）で使う短いモデル名。未設定時は CLI 名を返す。
  var shortDisplayLabel: String {
    guard let model, !model.isEmpty else { return cli }
    return model
  }
}

/// 全 11 状態の Orbe カスタムグリフ。`.cancelled` は中断ログ行と同じ警告記号、
/// `.idle` は休止（`isSuspended`）のときだけ休止記号にする。
struct HarnessSessionStateGlyph: View {
  let state: HarnessSessionState
  var isSuspended = false
  let size: CGFloat

  var body: some View {
    switch state {
    case .connecting, .working, .waitingChild, .waitingParent, .waitingRecovery:
      StatusGlyphView(kind: .working, size: size)
    case .permission, .waitingUser:
      StatusGlyphView(kind: .waiting, size: size)
    case .done:
      StatusGlyphView(kind: .done, size: size)
    case .failed:
      MarkGlyph(kind: .failure, width: size, color: Color.theme.danger)
    case .cancelled:
      MarkGlyph(kind: .warning, width: size, color: Color.theme.conflict)
    case .idle:
      StatusGlyphView(kind: isSuspended ? .dormant : .idle, size: size)
    }
  }
}
