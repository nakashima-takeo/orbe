import Foundation

/// ハーネス画面から上位（`WindowController`）へ通知・照会する操作クロージャ束。
struct HarnessStreamActions {
  var onRetryConnect: () -> Void = {}
  /// アダプタ設定画面を開く入口（`u12` で専用画面へ差し替える）。
  var onOpenAdapterSettings: (HarnessAgentKind?) -> Void = { _ in }
  var onOpenModelPalette: () -> Void = {}
  var onOpenApprovalPolicyPalette: () -> Void = {}
  var onOpenSessionsPalette: () -> Void = {}
  var onOpenUsagePopover: () -> Void = {}
  var onOpenStashPopover: () -> Void = {}
  /// 0 ターン目の初回入力で接続を始める。接続を開始したときだけ `true`。
  var onSubmitFreshFirstInput: (_ input: HarnessHumanInput) -> Bool = { _ in false }
  var onCancelFreshConnect: () -> Void = {}
  var onSetDraftModel: (_ model: String?, _ kind: HarnessAgentKind) -> Void = { _, _ in }
  var onReturnToDraft: () -> Void = {}
  var loadInputHistory: (_ cwd: String) -> [String] = { _ in [] }
  var loadTrustedSkills: @MainActor (_ cwd: String) async -> [HarnessExtensionRuntimeSkill] = { _ in
    []
  }
  var onStreamStateChanged: () -> Void = {}
  var onAdjustTextZoom: @MainActor (HarnessTextZoom.Adjustment) -> Void = { _ in }
  /// ログと回答の本文が指すファイルを開く。`cwd` は会話の作業場所。
  var onOpenFile: (_ request: HarnessFileOpenRequest, _ cwd: String) -> Void = { _, _ in }

  static let none = HarnessStreamActions()
}
