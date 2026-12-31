import Foundation

extension L10n {
  static let harnessSettingsTable: [L10nKey: (ja: String, en: String)] = [
    .chromeSettingsTooltip: ("設定 (⌘,)", "Settings (⌘,)"),

    .settingsSectionAppearance: ("外観", "Appearance"),
    .settingsSectionAgents: ("エージェント", "Agents"),
    .settingsSectionNotifications: ("通知", "Notifications"),
    .settingsSectionWorkflow: ("ワークフロー", "Workflow"),
    .settingsSectionHarness: ("ハーネス", "Harness"),
    .settingsSectionApp: ("アプリ", "App"),

    .settingsHarnessTargetUnresolved: ("未解決", "Unresolved"),
    .settingsHarnessDbUnavailable: (
      "設定データベースを利用できないため編集できません。",
      "The settings database is unavailable for editing."
    ),
    .settingsHarnessErrSaveFailed: ("設定の保存に失敗しました。", "Failed to save settings."),

    .settingsHarnessInstructionsLabel: ("ローカル指示", "Local Instructions"),
    .settingsHarnessInstructionsBreadcrumb: ("‹ ローカル指示", "‹ Local Instructions"),
    .settingsHarnessInstructionsLayerRepo: ("リポジトリ共通", "Repository"),
    .settingsHarnessInstructionsLayerWs: ("workspace 固有", "Workspace"),
    .settingsHarnessInstructionsLayerGlobal: ("グローバル", "Global"),
    .settingsHarnessInstructionsScopeRepo: (
      "%@（全 worktree で共有）", "%@ (shared across all worktrees)"
    ),
    .settingsHarnessInstructionsScopeWs: (
      "%@（この workspace のみ）", "%@ (this workspace only)"
    ),
    .settingsHarnessInstructionsScopeGlobal: (
      "全リポジトリ・workspace に適用", "Applies to all repositories and workspaces"
    ),
    .settingsHarnessInstructionsNonGitTitle: (
      "リポジトリ共通指示は git リポジトリでのみ編集できます",
      "Repository instructions are only available in a git repository"
    ),
    .settingsHarnessInstructionsNonGitBody: (
      "現在の対象は git 管理外のフォルダまたは未解決のため編集できません。「workspace 固有」または「グローバル」層を使用してください。",
      "The current target is not a git repository or could not be resolved. "
        + "Use the Workspace or Global layer instead."
    ),
    .settingsHarnessInstructionsPlaceholder: (
      "この層に追加する指示を入力してください", "Enter instructions for this layer"
    ),
    .settingsHarnessInstructionsClear: ("クリア", "Clear"),
    .settingsHarnessInstructionsBadgeUnsaved: ("未保存", "Unsaved"),
    .settingsHarnessInstructionsBadgeSaved: ("保存済み", "Saved"),
    .settingsHarnessInstructionsBadgeDeleted: ("削除済み", "Deleted"),
    .settingsHarnessInstructionsByteUsage: ("%@ / 1.00 MiB", "%@ / 1.00 MiB"),
    .settingsHarnessInstructionsErrTooLarge: (
      "1 MiB の上限を超えています（現在 %@ MiB）。保存されていません。",
      "Exceeds the 1 MiB limit (currently %@ MiB). Not saved."
    ),
    .settingsHarnessInstructionsErrNul: ("NUL バイトは使用できません。", "NUL bytes are not allowed."),
    .settingsHarnessInstructionsNextNote: (
      "保存した内容は、新規会話または再開時の次回接続から反映されます（稼働中のセッションには自動適用されません）。",
      "Saved changes apply on the next connection for new or resumed conversations "
        + "(running sessions are not updated automatically)."
    ),
    .settingsHarnessInstructionsHintEditable: (
      "⇥ 層を切替   ↵ 改行   esc 戻る", "⇥ Switch layer   ↵ Newline   esc Back"
    ),
    .settingsHarnessInstructionsHintReadOnly: (
      "⇥ 層を切替   ←/esc 戻る", "⇥ Switch layer   ←/esc Back"
    ),

    .settingsHarnessSharedRulesLabel: ("チーム共有ルール", "Team Shared Rules"),
    .settingsHarnessSharedRulesBreadcrumb: ("‹ チーム共有ルール", "‹ Team Shared Rules"),
    .settingsHarnessSharedDetailBreadcrumb: (
      "‹ チーム共有ルール › %@", "‹ Team Shared Rules › %@"
    ),
    .settingsHarnessSharedTabGlobal: ("グローバル既定", "Global Default"),
    .settingsHarnessSharedTabRepository: ("このリポジトリ", "This Repository"),
    .settingsHarnessSharedTabFolder: ("このフォルダ", "This Folder"),
    .settingsHarnessSharedCaption: (
      "既定は CLI 標準です。Orbe で補完したファイルは SHA-256 の信頼確認後にプロンプトへ追記されます。",
      "Defaults to CLI native. Files appended by Orbe are included after SHA-256 trust review."
    ),
    .settingsHarnessSharedModeCliNative: ("CLI 標準", "CLI native"),
    .settingsHarnessSharedModeOrbeAppend: ("Orbe で補完", "Orbe append"),
    .settingsHarnessSharedRepoOverrideNote: ("（このリポジトリでは %@）", "(this repository: %@)"),
    .settingsHarnessSharedFolderOverrideNote: ("（このフォルダでは %@）", "(this folder: %@)"),
    .settingsHarnessSharedTargetUnresolved: (
      "対象リポジトリを解決できないため、このリポジトリの上書きはできません。",
      "Repository overrides are unavailable because the target could not be resolved."
    ),
    .settingsHarnessSharedStatusTrusted: ("信頼済み", "Trusted"),
    .settingsHarnessSharedStatusUntrusted: ("未信頼（確認して有効化）", "Untrusted (review to trust)"),
    .settingsHarnessSharedStatusDigestChanged: ("内容変更により未信頼", "Untrusted (content changed)"),
    .settingsHarnessSharedAbsentTrust: (
      "ファイル不在（過去の信頼記録あり）", "File missing (previous trust record)"
    ),
    .settingsHarnessSharedStatusAbsent: ("ファイルが見つかりません", "File not found"),
    .settingsHarnessSharedCliNativeTrust: (
      "CLI 標準（過去の信頼記録あり）", "CLI native (previous trust record)"
    ),
    .settingsHarnessSharedStatusCliNative: (
      "CLI 標準（全 CLI が Orbe 補完オフ）", "CLI native (Orbe append off for all CLIs)"
    ),
    .settingsHarnessSharedStatusUnresolved: (
      "対象未解決のため読み込みません", "Not loaded (target unresolved)"
    ),
    .settingsHarnessSharedStatusDbUnavailable: (
      "設定データベース利用不可のため評価しません", "Not evaluated (settings database unavailable)"
    ),
    .settingsHarnessSharedHintGlobal: (
      "↵/→ 切替・確認   ⇥ タブ   ←/esc 戻る", "↵/→ Toggle / Review   ⇥ Tab   ←/esc Back"
    ),
    .settingsHarnessSharedHintRepository: (
      "↵/→ 切替・確認   ⌫ 継承に戻す   ⇥ タブ   ←/esc 戻る",
      "↵/→ Toggle / Review   ⌫ Reset   ⇥ Tab   ←/esc Back"
    ),
    .settingsHarnessSharedBadgeTrusted: ("信頼済み", "Trusted"),
    .settingsHarnessSharedBadgeUntrusted: ("未信頼", "Untrusted"),
    .settingsHarnessSharedBadgeChanged: ("変更検出", "Changed"),
    .settingsHarnessSharedBadgeInvalid: ("異常診断", "Invalid"),
    .settingsHarnessSharedBadgeAbsent: ("不在", "Missing"),
    .settingsHarnessSharedBadgeCliNative: ("CLI 標準", "CLI native"),
    .settingsHarnessSharedBadgeUnresolved: ("対象未解決", "Unresolved"),
    .settingsHarnessSharedBadgeDbUnavailable: ("DB 利用不可", "DB unavailable"),
    .settingsHarnessSharedDigestLabel: ("SHA-256", "SHA-256"),
    .settingsHarnessSharedRecordedDigestLabel: ("記録済み SHA-256", "Recorded SHA-256"),
    .settingsHarnessSharedPreviewTitle: ("本文プレビュー", "Content preview"),
    .settingsHarnessSharedCopyRaw: ("原文をコピー", "Copy full text"),
    .settingsHarnessSharedCopiedRaw: ("コピー済み", "Copied"),
    .settingsHarnessSharedHiddenWarn: (
      "不可視文字または制御文字が含まれるため、\\u{XXXX} 形式で可視表示しています。原文全体を確認してから信頼してください。",
      "Contains invisible or control characters, shown as \\u{XXXX}. "
        + "Review the full text before trusting."
    ),
    .settingsHarnessSharedTruncatedWarn: (
      "先頭 32,768 文字のみを表示しています。未表示の後半を含むファイル全体が信頼対象になります。",
      "Showing only the first 32,768 characters. "
        + "Trust applies to the entire file, including trailing content."
    ),
    .settingsHarnessSharedEmptyContentNote: (
      "内容は空です（有効化してもプロンプトには追記されません）。",
      "The file is empty (trusting it will not append anything to the prompt)."
    ),
    .settingsHarnessSharedActionTrust: ("信頼して有効化", "Trust & Enable"),
    .settingsHarnessSharedActionRevoke: ("信頼を取り消す", "Revoke Trust"),
    .settingsHarnessSharedDetailHintBoth: (
      "↵ 信頼して有効化   ⌫ 信頼を取り消す   ←/esc 一覧へ戻る",
      "↵ Trust & Enable   ⌫ Revoke Trust   ←/esc Back to list"
    ),
    .settingsHarnessSharedDetailHintTrustOnly: (
      "↵ 信頼して有効化   ←/esc 一覧へ戻る", "↵ Trust & Enable   ←/esc Back to list"
    ),
    .settingsHarnessSharedDetailHintRevoke: (
      "⌫ 信頼を取り消す   ←/esc 一覧へ戻る", "⌫ Revoke Trust   ←/esc Back to list"
    ),
    .settingsHarnessSharedDetailHintBackOnly: ("←/esc 一覧へ戻る", "←/esc Back to list"),

    .settingsHarnessPreviewLabel: ("合成プレビュー", "Composed Preview"),
    .settingsHarnessPreviewBreadcrumb: ("‹ 合成プレビュー", "‹ Composed Preview"),
    .settingsHarnessPreviewRootAgent: ("親 (s1)", "Parent (s1)"),
    .settingsHarnessPreviewAgentRepo: ("%@（リポジトリ）", "%@ (Repository)"),
    .settingsHarnessPreviewAgentUser: ("%@（ユーザー）", "%@ (User)"),
    .settingsHarnessPreviewCharCountOne: ("%lld 文字", "%lld char"),
    .settingsHarnessPreviewCharCountOther: ("%lld 文字", "%lld chars"),
    .settingsHarnessPreviewCopy: ("コピー", "Copy"),
    .settingsHarnessPreviewCopied: ("コピー済み", "Copied"),
    .settingsHarnessPreviewDbUnavailable: (
      "設定データベースを利用できないため、ローカル指示・チーム共有設定・リポジトリ信頼・プラグイン設定・"
        + "モデル使い分けは反映されていません。",
      "The settings database is unavailable. Local instructions, team shared settings, "
        + "repository trust, plugin settings, and model guidance are not applied."
    ),
    .settingsHarnessPreviewSummaryTitle: ("合成構成", "Composition"),
    .settingsHarnessPreviewLayerGlobal: ("グローバル指示", "Global instructions"),
    .settingsHarnessPreviewLayerShared: ("チーム共有補完", "Team shared supplement"),
    .settingsHarnessPreviewLayerRepo: ("リポジトリ共通指示", "Repository instructions"),
    .settingsHarnessPreviewLayerWorkspace: ("workspace 固有指示", "Workspace instructions"),
    .settingsHarnessPreviewLayerModelPriority: ("モデル使い分け", "Model guidance"),
    .settingsHarnessPreviewModelNotesOne: ("適用あり（%lld 件のメモ）", "Applied (%lld note)"),
    .settingsHarnessPreviewModelNotesOther: ("適用あり（%lld 件のメモ）", "Applied (%lld notes)"),
    .settingsHarnessPreviewAppliedOne: ("適用あり（%lld 文字）", "Applied (%lld char)"),
    .settingsHarnessPreviewAppliedOther: ("適用あり（%lld 文字）", "Applied (%lld chars)"),
    .settingsHarnessPreviewUnset: ("未設定", "Unset"),
    .settingsHarnessPreviewNonGit: ("非 git（対象外）", "Non-git (not applicable)"),
    .settingsHarnessPreviewUnresolved: ("対象未解決", "Target unresolved"),
    .settingsHarnessPreviewSharedUntrusted: ("未信頼のため保留", "Held (untrusted)"),
    .settingsHarnessPreviewSharedInvalid: ("異常診断", "Invalid"),
    .settingsHarnessPreviewSharedAbsent: ("不在", "Missing"),
    .settingsHarnessPreviewSharedEmpty: ("空ファイル", "Empty file"),
    .settingsHarnessPreviewCatalogSummary: (
      "スキル %lld 件 · エージェント %lld 件", "Skills: %lld · Agents: %lld"
    ),
    .settingsHarnessPreviewAgentBodyApplied: ("エージェントの指示あり", "Agent instructions included"),
    .settingsHarnessPreviewAgentBodyMissing: ("エージェントの指示なし", "No agent instructions"),
    .settingsHarnessPreviewHiddenWarn: (
      "不可視文字または制御文字が含まれるため、\\u{XXXX} 形式で可視表示しています（「コピー」は原文をコピーします）。",
      "Contains invisible or control characters, shown as \\u{XXXX} (Copy copies the original text)."
    ),
    .settingsHarnessPreviewTruncatedNote: (
      "先頭 32,768 文字を表示しています。全文は「コピー」ボタンで取得できます。",
      "Showing the first 32,768 characters. Use Copy for the full text."
    ),
    .settingsHarnessPreviewHint: ("⇥ CLI を切替   ←/esc 戻る", "⇥ Switch CLI   ←/esc Back"),
    .settingsHarnessPreviewLayerOrbe: ("リポジトリ .orbe/", "Repository .orbe/"),
    .settingsHarnessPreviewOrbeUntrusted: ("未信頼（非読込）", "Untrusted (not loaded)"),
    .settingsHarnessPreviewOrbeDbUnavailable: ("DB 利用不可（非読込）", "DB unavailable (not loaded)"),
    .settingsHarnessPreviewPartiallyLoaded: ("一部未読込", "Partially loaded"),
  ]
}
