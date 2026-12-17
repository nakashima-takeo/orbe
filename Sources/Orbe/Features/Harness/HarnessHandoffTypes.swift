import Foundation

/// 親ハンドオフで新親へ適用するモデルの指定。
enum HarnessHandoffModelSelection: Equatable, Sendable {
  /// 明示モデル指定（構文検証のうえ `.required` で fail-closed 適用）。
  case explicit(String)
  /// 既定モデル適用（`.fallbackToCurrent` で適用。`nil` は CLI 標準既定）。
  case defaultModel(String?)
}

/// 別 CLI への親ハンドオフを拒否する理由。先頭 5 分類は同一 CLI のモデル切替（`HarnessModelSwitchBlocker`）と一致する。
enum HarnessParentHandoffBlocker: Equatable, Sendable {
  case closing
  case switching
  case approvalPolicySwitching
  case notReady
  case turnActive
  case pendingInquiries
  case activeChildrenOrWaits

  init(_ blocker: HarnessModelSwitchBlocker) {
    switch blocker {
    case .closing: self = .closing
    case .switching: self = .switching
    case .approvalPolicySwitching: self = .approvalPolicySwitching
    case .notReady: self = .notReady
    case .turnActive: self = .turnActive
    }
  }

  var message: String {
    switch self {
    case .closing: "会話は終了しています。"
    case .switching: "モデル切替または親 CLI の切り替えを実行中のため切り替えられません。"
    case .approvalPolicySwitching: "承認ポリシーの切替を実行中のため親 CLI を切り替えられません。"
    case .notReady: "親セッションが接続完了状態ではないため親 CLI を切り替えられません。"
    case .turnActive: "親セッションのターン進行中または開始待ち中は親 CLI を切り替えられません。"
    case .pendingInquiries: "未回答の問い合わせがあるため親 CLI を切り替えられません。"
    case .activeChildrenOrWaits: "稼働中・待ち中の子セッションまたは未配信の報告があるため親 CLI を切り替えられません。"
    }
  }
}

enum HarnessParentHandoffResult: Equatable, Sendable {
  case switched(kind: HarnessAgentKind, model: String?)
  case rejected(String)
}

struct HarnessHandoffChangedFile: Codable, Equatable, Sendable {
  let path: String
  let addedLines: Int?
  let removedLines: Int?
}

struct HarnessHandoffResumableChild: Codable, Equatable, Sendable {
  let id: String
  let role: String
  let kind: HarnessAgentKind
  let model: String?
}

/// 親ハンドオフ境界ログ（`entry_type = "parent-handoff"`）。新親へ渡した引き継ぎ本文は持たず、構造化要約メタのみを記録する。
struct HarnessParentHandoffEntry: Equatable, Sendable {
  let fromKind: HarnessAgentKind
  let fromModel: String?
  let toKind: HarnessAgentKind
  let toModel: String?
  let recentTurnCount: Int
  let changedFiles: [HarnessHandoffChangedFile]
  let totalChangedFileCount: Int
  let resumableChildren: [HarnessHandoffResumableChild]
  let totalResumableChildCount: Int
}

extension HarnessParentHandoffEntry {
  static func decode(
    from c: KeyedDecodingContainer<HarnessEntry.EntryCodingKeys>
  ) throws -> HarnessParentHandoffEntry {
    let entry = HarnessParentHandoffEntry(
      fromKind: try c.decode(HarnessAgentKind.self, forKey: .fromKind),
      fromModel: try c.decodeIfPresent(String.self, forKey: .fromModel),
      toKind: try c.decode(HarnessAgentKind.self, forKey: .toKind),
      toModel: try c.decodeIfPresent(String.self, forKey: .toModel),
      recentTurnCount: try c.decode(Int.self, forKey: .recentTurnCount),
      changedFiles: try c.decode([HarnessHandoffChangedFile].self, forKey: .changedFiles),
      totalChangedFileCount: try c.decode(Int.self, forKey: .totalChangedFileCount),
      resumableChildren: try c.decode(
        [HarnessHandoffResumableChild].self, forKey: .resumableChildren),
      totalResumableChildCount: try c.decode(Int.self, forKey: .totalResumableChildCount)
    )
    guard entry.isConsistent else {
      throw DecodingError.dataCorruptedError(
        forKey: .type, in: c, debugDescription: "inconsistent parent-handoff entry")
    }
    return entry
  }

  func encode(to c: inout KeyedEncodingContainer<HarnessEntry.EntryCodingKeys>) throws {
    try c.encode(fromKind, forKey: .fromKind)
    try c.encodeIfPresent(fromModel, forKey: .fromModel)
    try c.encode(toKind, forKey: .toKind)
    try c.encodeIfPresent(toModel, forKey: .toModel)
    try c.encode(recentTurnCount, forKey: .recentTurnCount)
    try c.encode(changedFiles, forKey: .changedFiles)
    try c.encode(totalChangedFileCount, forKey: .totalChangedFileCount)
    try c.encode(resumableChildren, forKey: .resumableChildren)
    try c.encode(totalResumableChildCount, forKey: .totalResumableChildCount)
  }

  /// 件数の非負・総数と一覧の整合・識別子の非空を満たすか。
  var isConsistent: Bool {
    recentTurnCount >= 0
      && totalChangedFileCount >= changedFiles.count
      && totalResumableChildCount >= resumableChildren.count
      && changedFiles.allSatisfy { file in
        !file.path.isEmpty && (file.addedLines ?? 0) >= 0 && (file.removedLines ?? 0) >= 0
      }
      && resumableChildren.allSatisfy { !$0.id.isEmpty && !$0.role.isEmpty }
  }
}
