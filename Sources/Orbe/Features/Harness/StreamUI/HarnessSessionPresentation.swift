import SwiftUI

/// セッション状態（全 11 状態）のグリフ・短縮表示名・重複識別 ID を 1 箇所で解決する表示ヘルパ。
/// セッション一覧・パンくず・進行中表示・確認カードの発生元リンクが共有する。
enum HarnessSessionPresentation {
  /// 非ルートセッションの解決済み短縮表示名。無害化済みの役割名があればそれ、無ければ ID。
  static func nonRootDisplayName(id: String, role: String?) -> String {
    if let role = HarnessTextSanitizer.sanitizeOptionalTitle(role), !role.isEmpty {
      return role
    }
    return id
  }

  /// セッションの短縮表示名。親は「メイン」、子は無害化済みの役割名、役割が無ければ ID。
  static func shortName(
    id: String,
    isRoot: Bool,
    role: String?,
    localization: LocalizationStore
  ) -> String {
    if isRoot { return localization.string(.harnessBreadcrumbRootLabel) }
    return nonRootDisplayName(id: id, role: role)
  }

  /// 会話内の非ルートセッション間で解決済み表示名が 2 件以上重複するとき、表示名が自身の ID と異なる行へ
  /// 識別用 ID を割り当てる。セッション一覧・パンくず本体・畳みメニューが共有する。
  static func disambiguationIds(
    for sessions: [HarnessStreamSessionSummary]
  ) -> [String: String] {
    var resolved: [(id: String, name: String)] = []
    var counts: [String: Int] = [:]
    for session in sessions where !session.isRoot {
      let name = nonRootDisplayName(id: session.id, role: session.role)
      resolved.append((session.id, name))
      counts[name, default: 0] += 1
    }
    var result: [String: String] = [:]
    for entry in resolved where (counts[entry.name] ?? 0) >= 2 && entry.name != entry.id {
      result[entry.id] = entry.id
    }
    return result
  }
}

/// `gpt-5.4 (codex)` 表記の部品（ハーネス画面でモデルと CLI を並べる全箇所で共有する）。
struct HarnessModelPairParts: Equatable, Sendable {
  /// 無害化して `<cli>-` 接頭辞を除いたモデル名（未設定は `nil`）。
  let model: String?
  let cli: String

  /// モデル名を表示用に無害化し、先頭の重複 `<cli>-` 接頭辞（大文字小文字無視）を省く。
  /// 除去後が空になる場合は無害化済みの原本を返し、入力が `nil` または無害化後に空なら `nil` を返す。
  static func displayModelName(
    kind: HarnessAgentKind,
    model: String?,
    limit: Int = HarnessTextSanitizer.defaultTitleLimit
  ) -> String? {
    guard let safe = HarnessTextSanitizer.sanitizeOptionalTitle(model, limit: limit),
      !safe.isEmpty
    else { return nil }
    let prefix = "\(kind.rawValue)-"
    if safe.lowercased().hasPrefix(prefix) {
      let rest = String(safe.dropFirst(prefix.count))
      if !rest.isEmpty { return rest }
    }
    return safe
  }

  /// モデル未設定時は `unsetLabel` をモデル名の位置に置く（無ければ CLI 名だけ）。
  static func modelPair(
    kind: HarnessAgentKind,
    model: String?,
    unsetLabel: String? = nil
  ) -> HarnessModelPairParts {
    HarnessModelPairParts(
      model: displayModelName(kind: kind, model: model) ?? unsetLabel,
      cli: kind.rawValue)
  }

  /// 表示するモデル名（未設定・空は `nil`）。
  var namedModel: String? {
    guard let model, !model.isEmpty else { return nil }
    return model
  }

  /// モデル名に添える CLI 名。モデル名が無ければ括弧を付けない。
  var cliLabel: String {
    namedModel == nil ? cli : "(\(cli))"
  }

  var plainText: String {
    guard let namedModel else { return cli }
    return "\(namedModel) \(cliLabel)"
  }

  /// 狭い 1 行（作業ステップ行・ハンドオフ境界ピル・セッション一覧）で使う短いモデル名。未設定時は CLI 名を返す。
  var shortDisplayLabel: String {
    namedModel ?? cli
  }
}

/// 全 11 状態の Orbe カスタムグリフ。`.cancelled` は中断ログ行と同じ警告記号にする。
struct HarnessSessionStateGlyph: View {
  let state: HarnessSessionState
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
      StatusGlyphView(kind: .idle, size: size)
    }
  }
}
