import Foundation

extension L10n {
  static let requestsTable: [L10nKey: (ja: String, en: String)] = [
    .requestAllow: ("許可", "Allow"),
    .requestAllowAlways: ("今後も許可", "Always Allow"),
    .requestReject: ("拒否", "Reject"),
    .requestPlanAcceptEdits: ("承認（編集は自動で許可）", "Approve (Auto-Allow Edits)"),
    .requestPlanConfirmEdits: ("承認（編集ごとに確認）", "Approve (Confirm Each Edit)"),
    .requestPlanRevise: ("修正を依頼", "Request Changes"),
    .requestScopeRules: ("次の操作を、確認なしで許可します。", "Allows these actions without asking:"),
    .requestScopeDirectories: (
      "次のフォルダーを、作業フォルダーに加えます。", "Adds these folders to the working directories:"
    ),
    .requestScopeAcceptEdits: (
      "作業フォルダーの中のファイルの編集と、作成・移動・コピー・削除のコマンドを、確認なしで許可します。",
      "Allows file edits, and commands that create, move, copy, or delete files, in the working"
        + " directories without asking."
    ),
    .requestScopeSession: ("有効な範囲: この会話の間", "Scope: this conversation"),
    .requestScopeLocal: (
      "有効な範囲: このプロジェクト（自分だけ）", "Scope: this project (only you)"
    ),
    .requestScopeProject: (
      "有効な範囲: このプロジェクト（共有する設定）", "Scope: this project (shared settings)"
    ),
    .requestScopeUser: ("有効な範囲: すべてのプロジェクト", "Scope: all projects"),
  ]
}
