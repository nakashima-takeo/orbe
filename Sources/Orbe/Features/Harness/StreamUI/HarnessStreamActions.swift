import Foundation

/// ハーネス画面から上位（`WindowController`）へ通知する操作クロージャ束。
struct HarnessStreamActions {
  var onRetryConnect: () -> Void
  /// アダプタ設定画面を開く入口（`u8` では既存の設定パレットへ接続し、`u12` で専用画面へ差し替える）。
  var onOpenAdapterSettings: (HarnessAgentKind?) -> Void

  init(
    onRetryConnect: @escaping () -> Void = {},
    onOpenAdapterSettings: @escaping (HarnessAgentKind?) -> Void = { _ in }
  ) {
    self.onRetryConnect = onRetryConnect
    self.onOpenAdapterSettings = onOpenAdapterSettings
  }

  static let none = HarnessStreamActions()
}
