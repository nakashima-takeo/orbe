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
  var loadInputHistory: (_ cwd: String) -> [String] = { _ in [] }
  var loadTrustedSkills: @MainActor (_ cwd: String) async -> [HarnessRuntimeSkill] = { _ in [] }
  var onStreamStateChanged: () -> Void = {}

  static let none = HarnessStreamActions()
}
