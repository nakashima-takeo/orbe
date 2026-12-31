import Foundation

extension L10n {
  static let settingsTable: [L10nKey: (ja: String, en: String)] = [
    .settingsScopeGlobal: ("グローバル", "Global"),
    .settingsScopeWorkspace: ("この workspace", "This workspace"),
    .settingsScopeWord: ("スコープ", "Scope"),
    .settingsInheritGlobal: ("グローバルを継承（%@）", "Inherit global (%@)"),
    .settingsWorkspaceOverrideNote: ("（この WS では %@）", "(this workspace: %@)"),
    .settingsInheritedNote: ("（継承）", "(inherited)"),
    .settingsFilterPlaceholder: ("設定を絞り込み", "Filter settings"),
    .settingsRootHintWorkspace: (
      "↵/→ 開く   ←→ 増減/切替   delete 継承へ戻す   esc 閉じる",
      "↵/→ Open   ←→ Adjust/Toggle   delete Reset to inherited   esc Close"
    ),
    .settingsRootHintGlobal: (
      "↵/→ 開く   ←→ 増減/切替   esc 閉じる", "↵/→ Open   ←→ Adjust/Toggle   esc Close"
    ),
    .settingsNoMatch: ("一致する設定がありません", "No matching settings"),
    .settingsThemeBreadcrumb: ("‹ テーマ", "‹ Theme"),
    .settingsAgentBreadcrumb: ("‹ デフォルトエージェント", "‹ Default agent"),
    .settingsFontBreadcrumb: ("‹ フォント", "‹ Font"),
    .settingsFontFilterPlaceholder: ("フォントを絞り込み", "Filter fonts"),
    .settingsFontHint: ("↵ 適用   ←/esc 戻る", "↵ Apply   ←/esc Back"),
    .settingsNoFonts: ("フォントが見つかりません", "No fonts found"),
    .settingsNoMatchingFonts: ("一致するフォントがありません", "No matching fonts"),
    .settingsEmojiFontBreadcrumb: ("‹ 絵文字フォント", "‹ Emoji Font"),
    .settingsTabTitleFontBreadcrumb: ("‹ タブタイトルのフォント", "‹ Tab Title Font"),
    .settingsAgentIconsBreadcrumb: ("‹ エージェントアイコン", "‹ Agent icons"),
    .settingsSubHintOpen: ("↵/→ 開く   ←/esc 戻る", "↵/→ Open   ←/esc Back"),
    .settingsSubHintApply: ("↵ 設定   ←/esc 戻る", "↵ Set   ←/esc Back"),
    .settingsGlassDefault: ("Glass（既定）", "Glass (default)"),
    .settingsWorktreeDirBreadcrumb: ("‹ worktree の作成場所", "‹ Worktree Location"),
    .settingsWorktreeDirPlaceholder: (
      "テンプレート（空のまま確定で解除）", "Template (confirm empty to reset)"
    ),
    .settingsWorktreeDirHint: ("↵ 確定（空で解除）   esc 戻る", "↵ Apply (empty resets)   esc Back"),
    .settingsWorktreeDirDescParent: (
      "{parent} — リポジトリの親ディレクトリ", "{parent} — the repository's parent directory"
    ),
    .settingsWorktreeDirDescRepo: ("{repo} — リポジトリ名", "{repo} — the repository name"),
    .settingsWorktreeDirDescRepoPath: (
      "{repo_path} — リポジトリの場所", "{repo_path} — the repository's location"
    ),
    .settingsWorktreeDirDescSlug: (
      "{slug} — ブランチ名（/ は - にする）", "{slug} — the branch name (/ becomes -)"
    ),
    .settingsWorktreeDirDescTilde: ("先頭の ~ — ホームディレクトリ", "Leading ~ — your home directory"),
    .settingsWorktreeDirErrUnknownToken: ("不正なプレースホルダ: %@", "Invalid placeholder: %@"),
    .settingsWorktreeDirErrMissingSlug: ("{slug} を含めてください", "Template must include {slug}"),
    .settingsWorktreeDirErrNotAbsolute: (
      "絶対パスに解決される形にしてください（先頭 ~ 可）", "Must resolve to an absolute path (leading ~ allowed)"
    ),
    .settingsWorktreeDirWarnMissingRepo: (
      "{repo} も {repo_path} も無いため別リポジトリの同名ブランチと衝突します",
      "Without {repo} or {repo_path}, same-named branches of other repositories collide"
    ),
    .settingsWorktreeDirPresetSibling: ("リポジトリの隣（既定）", "Next to the repository (default)"),
    .settingsWorktreeDirPresetHome: ("ホームにまとめる", "Collect under home"),
    .settingsWorktreeDirPresetInside: ("リポジトリの中", "Inside the repository"),
    .settingsWorktreeDirPresetFlat: ("隣にフラット", "Flat beside the repository"),
    .settingsWorktreeDirCustom: ("カスタム…", "Custom…"),
    .settingsNotificationSoundBreadcrumb: ("‹ 通知音", "‹ Notification Sound"),
    .settingsNotificationSoundHint: (
      "↑↓ 選ぶと鳴る   ⇥ 完了⇄入力待ち   ↵ 適用   ←/esc 戻る",
      "↑↓ Preview   ⇥ Done⇄Waiting   ↵ Apply   ←/esc Back"
    ),
    .settingsNotificationSoundCaption: (
      "↑↓ で音を、⇥ で対象を切り替えると、その場ですぐ鳴る",
      "↑↓ picks the sound, ⇥ the event — either one plays instantly"
    ),
    .settingsNotificationSoundNone: ("なし", "None"),
    .settingsNotificationSoundOffRow: ("なし（オフ）", "None (off)"),
    .settingsNotificationSoundCustom: ("カスタム", "Custom"),
    .settingsSoundCustomHint: (
      "↵/→ 選ぶ・切替   ←/esc 戻る", "↵/→ Choose / Toggle   ←/esc Back"
    ),
    .settingsSoundCustomUnset: ("未設定", "Not set"),
    .settingsSoundCustomSameAsDoneValue: ("（完了と同じ）", "(same as done)"),
    .settingsSoundCustomErrUnreadable: ("読み込めない形式です（%@）", "Unsupported audio file (%@)"),
    .settingsSoundCustomErrSilent: ("音が入っていません（%@）", "No audio in this file (%@)"),
    .settingsSoundCustomErrStorage: (
      "音源を保存できませんでした", "Couldn't save the imported sound"
    ),
    .settingsAgentCmds: ("エージェントの起動コマンド", "Agent launch commands"),
    .settingsAgentCmdBreadcrumb: ("‹ エージェントの起動コマンド", "‹ Agent launch commands"),
    .settingsAgentCmdDefault: ("既定", "Default"),
    .settingsAgentCmdCustom: ("カスタム（%@）", "Custom (%@)"),
    .settingsAgentCmdWsOverrideNote: (
      "（この WS では %@ を上書き）", "(this workspace overrides %@)"
    ),
    .settingsAgentCmdHeading: ("%@ の起動コマンド", "%@ launch command"),
    .settingsAgentCmdScopeOverride: ("この workspace · 上書き", "This workspace · Override"),
    .settingsAgentCmdResetDefault: ("既定に戻す", "Reset to default"),
    .settingsAgentCmdResetInherited: ("グローバル継承に戻す", "Reset to inherited"),
    .settingsAgentCmdBadgeUnsaved: ("未保存", "Unsaved"),
    .settingsAgentCmdBadgeSaved: ("保存済み", "Saved"),
    .settingsAgentCmdBadgeResetDefault: ("既定に戻しました", "Reset to default"),
    .settingsAgentCmdBadgeResetInherited: ("継承に戻しました", "Reset to inherited"),
    .settingsAgentCmdHintGlobal: (
      "⇥ エージェント切替   ↵ 確定   空で ↵ 既定に戻す   esc 戻る",
      "⇥ Switch agent   ↵ Apply   Empty ↵ Reset to default   esc Back"
    ),
    .settingsAgentCmdHintWorkspace: (
      "⇥ エージェント切替   ↵ 確定   空で ↵ 継承に戻す   esc 戻る",
      "⇥ Switch agent   ↵ Apply   Empty ↵ Reset to inherited   esc Back"
    ),
    .settingsAgentCmdPlaceholderGlobal: (
      "空のまま確定すると既定に戻ります", "Confirm empty to reset to default"
    ),
    .settingsAgentCmdPlaceholderWs: (
      "空のまま確定するとグローバル継承に戻ります", "Confirm empty to reset to inherited"
    ),
    .settingsAgentCmdPreviewTitle: ("実行プレビュー", "Execution preview"),
    .settingsAgentCmdPreviewSyntaxError: ("構文エラー", "Syntax error"),
    .settingsAgentCmdPreviewNew: ("新規", "New"),
    .settingsAgentCmdPreviewResume: ("再開", "Resume"),
    .settingsAgentCmdPreviewFooter: (
      "既定: %@ · /bin/sh で実行（エイリアス・関数は非展開）",
      "Default: %@ · Runs via /bin/sh (aliases & functions not expanded)"
    ),
    .settingsAgentCmdPreviewGlobal: ("グローバル: %@", "Global: %@"),
    .settingsAgentCmdErrControlChar: (
      "改行や制御文字は含められません。1 行のコマンドとして入力してください。",
      "Control characters and newlines are not allowed. Enter a single-line command."
    ),
    .settingsAgentCmdErrSingleQuote: (
      "引用符 ' が閉じていません。修正してから確定してください。",
      "Unclosed single quote ('). Fix it before confirming."
    ),
    .settingsAgentCmdErrDoubleQuote: (
      "引用符 \" が閉じていません。修正してから確定してください。",
      "Unclosed double quote (\"). Fix it before confirming."
    ),
    .settingsAgentCmdErrSubstitution: (
      "%@ が閉じていません。修正してから確定してください。",
      "Unclosed %@. Fix it before confirming."
    ),
    .settingsAgentCmdErrGroup: (
      "%@ が閉じていません。修正してから確定してください。",
      "Unclosed %@. Fix it before confirming."
    ),
    .settingsAgentCmdErrHeredoc: (
      "ヒアドキュメント（<<）は 1 行の起動コマンドでは使えません。",
      "Heredocs (<<) cannot be used in a single-line launch command."
    ),
    .settingsAgentCmdErrTrailingSlash: (
      "末尾の単独 \\ は引き続く引数を壊します。取り除いてください。",
      "A trailing unescaped \\ breaks appended arguments. Remove it."
    ),
    .settingsAgentCmdErrComment: (
      "引用符外の # はコメントになり、再開引数や入力が渡らなくなります。",
      "An unquoted # starts a comment and drops appended arguments."
    ),
    .settingsAgentCmdErrConsecutiveOp: (
      "演算子 %@ の位置が不正です。コマンド構文を修正してください。",
      "Unexpected operator %@. Fix the command syntax."
    ),
    .settingsAgentCmdErrTrailingOp: (
      "末尾の %@ に続くコマンドまたは対象が不足しています。",
      "Missing command or target after trailing %@."
    ),
    .settingsAgentCmdErrCompoundEnd: (
      "末尾が %@ で終わる構文には再開引数や入力を連結できません。",
      "Commands ending with %@ cannot receive appended arguments."
    ),
    .settingsAgentCmdErrNoCommand: (
      "実行するコマンド名がありません。環境変数やリダイレクトの後ろにコマンドを指定してください。",
      "No command to execute. Specify a command after variable assignments or redirections."
    ),
    .settingsAgentCmdErrShellSyntax: (
      "/bin/sh の構文エラーがあります。コマンド構文を確認してください。",
      "Invalid /bin/sh command syntax. Check the command."
    ),
    .settingsAgentCmdWarnNoDaemon: (
      "--no-daemon が含まれていません。共有デーモン経由になると、会話の復元・応答文の取得・Orbe の MCP ツールが使えません（このまま確定できます）。",
      "--no-daemon is missing. Via the shared daemon, conversation restore, response text, "
        + "and Orbe's MCP tools are unavailable (you can still confirm)."
    ),
    .settingsAgentCmdWarnSkipPerms: (
      "--dangerously-skip-permissions が含まれていません。agy がコマンドの実行などの前に、確認で止まることがあります（このまま確定できます）。",
      "--dangerously-skip-permissions is missing. agy may stop for confirmation before steps "
        + "such as running a command (you can still confirm)."
    ),
    .settingsAgentCmdWarnCompound: (
      "複合コマンド（; / && / || / | / &）が含まれています。再開引数や最初の入力は末尾のコマンドにだけ渡されます（このまま確定できます）。",
      "Compound command (; / && / || / | / &) detected. Resume arguments and initial input are "
        + "passed only to the final command (you can still confirm)."
    ),

    .settingsFontSize: ("フォントサイズ", "Font Size"),
    .settingsFontFamily: ("フォント", "Font"),
    .settingsEmojiFont: ("絵文字フォント", "Emoji Font"),
    .settingsEmojiFontNoto: ("Noto（同梱）", "Noto (bundled)"),
    .settingsEmojiFontApple: ("Apple（システム）", "Apple (system)"),
    .settingsTabTitleFont: ("タブタイトルのフォント", "Tab Title Font"),
    .settingsTabTitleFontSystemName: ("システム等幅", "System monospace"),
    .settingsTheme: ("テーマ", "Theme"),
    .settingsDefaultAgent: ("デフォルトエージェント", "Default Agent"),
    .settingsHarnessFallback: ("ハーネスのフォールバック", "Harness Fallback"),
    .settingsHarnessFallbackThreshold: ("退避しきい値", "Fallback Threshold"),
    .settingsHarnessFallbackOverage: ("従量課金枠", "Overage Usage"),
    .settingsHarnessFallbackLimitOnly: ("100%（上限のみ）", "100% (limit only)"),
    .settingsHarnessFallbackOverageNever: ("使わない", "Never"),
    .settingsHarnessFallbackOverageAfterPlan: ("定額後に使う", "After plan limit"),
    .settingsHarnessFallbackBreadcrumb: ("‹ ハーネスのフォールバック", "‹ Harness Fallback"),
    .settingsHarnessFallbackSecPriority: ("優先順", "Priority"),
    .settingsHarnessFallbackSecAuto: ("自動切替", "Automatic Switching"),
    .settingsHarnessFallbackNone: ("なし", "None"),
    .settingsHarnessFallbackDbUnavailable: ("DB 利用不可", "DB unavailable"),
    .settingsHarnessFallbackDbUnavailableRow: (
      "設定データベースを利用できないため、優先順を参照・変更できません。",
      "Settings database is unavailable; the priority cannot be viewed or changed."
    ),
    .settingsHarnessFallbackUnset: ("未設定（フォールバックなし）", "Not set (no fallback)"),
    .settingsHarnessFallbackAdd: ("候補を追加", "Add candidate"),
    .settingsHarnessFallbackHint: (
      "↵ 置換   → メモ   ⌥↑↓ 順序   ⌫ 削除   ←/esc 戻る",
      "↵ Replace   → Note   ⌥↑↓ Reorder   ⌫ Remove   ←/esc Back"
    ),
    .settingsHarnessFallbackCaption: (
      "ハーネス全体で共通のモデル優先順と自動切替条件です。",
      "Model priority and auto-switch conditions shared across Harness."
    ),
    .settingsHarnessFallbackEditNote: ("用途メモを編集", "Edit usage note"),
    .settingsHarnessFallbackMoveUp: ("上へ (⌥↑)", "Move up (⌥↑)"),
    .settingsHarnessFallbackMoveDown: ("下へ (⌥↓)", "Move down (⌥↓)"),
    .settingsHarnessFallbackRemove: ("削除 (⌫)", "Remove (⌫)"),
    .settingsHarnessFallbackStatusUninstalled: ("未導入", "Not installed"),
    .settingsHarnessFallbackStatusConfigError: ("設定エラー", "Config error"),
    .settingsHarnessFallbackStatusLimit: ("上限", "Limit"),
    .settingsHarnessFallbackStatusOverage: ("従量枠", "Overage"),
    .settingsHarnessFallbackPickerCrumb: ("‹ 候補を選択", "‹ Select candidate"),
    .settingsHarnessFallbackPickerPlaceholder: ("CLI やモデルで絞り込み…", "Filter by CLI or model…"),
    .settingsHarnessFallbackPickerAdded: ("追加済み", "Added"),
    .settingsHarnessFallbackPickerCreate: ("%1$@ に「%2$@」を追加", "Add \"%2$@\" to %1$@"),
    .settingsHarnessFallbackPickerHint: (
      "↑↓ 選択   ↵ 決定   → effort   esc 戻る",
      "↑↓ Select   ↵ Choose   → effort   esc Back"
    ),
    .settingsHarnessFallbackEffortHint: (
      "↑↓ 選択   ↵ 決定   ←/esc 戻る", "↑↓ Select   ↵ Choose   ←/esc Back"
    ),
    .settingsHarnessFallbackPickerNoMatch: ("一致する候補はありません", "No matching candidates"),
    .settingsHarnessFallbackNoteCrumb: ("‹ 用途メモ", "‹ Usage Note"),
    .settingsHarnessFallbackNoteHint: (
      "↵ 保存（空で削除）   esc キャンセル", "↵ Save (empty to clear)   esc Cancel"
    ),
    .settingsHarnessFallbackNoteLabel: ("用途メモ", "Usage note"),
    .settingsHarnessFallbackNotePlaceholder: ("例: 設計・複雑な調査", "e.g. Design and complex research"),
    .settingsHarnessFallbackNoteFooter: (
      "システムプロンプトの「モデル使い分け」に反映されます。空のまま確定すると削除されます。",
      "Added to the system prompt as model guidance. Save it empty to remove it."
    ),
    .settingsHarnessFallbackNoteErrNewline: (
      "改行は使用できません。1 行で入力してください。", "Line breaks are not allowed. Enter a single line."
    ),
    .settingsHarnessFallbackNoteErrForbidden: (
      "制御文字や不可視文字は使用できません。", "Control and hidden characters are not allowed."
    ),
    .settingsHarnessFallbackNoteErrTooLong: (
      "%lld 文字以内で入力してください。", "Enter at most %lld characters."
    ),
    .settingsHarnessApprovalPolicy: ("ハーネスの承認ポリシー", "Harness Approval Policy"),
    .settingsHarnessApprovalPolicyBreadcrumb: (
      "‹ ハーネスの承認ポリシー", "‹ Harness Approval Policy"
    ),
    .harnessApprovalPolicyAsk: ("Ask", "Ask"),
    .harnessApprovalPolicyAuto: ("Auto", "Auto"),
    .harnessApprovalPolicyNever: ("Allow all", "Allow all"),
    .harnessApprovalPolicyAskDesc: ("ツール実行の前に毎回確認", "Confirm before every tool action"),
    .harnessApprovalPolicyAutoDesc: ("安全な操作のみ自動で許可", "Auto-approve safe actions only"),
    .harnessApprovalPolicyNeverDesc: (
      "すべての操作を確認せず実行", "Run all actions without confirmation"
    ),
    .settingsAgentCommandClaude: ("claude の起動コマンド", "claude Launch Command"),
    .settingsAgentCommandCodex: ("codex の起動コマンド", "codex Launch Command"),
    .settingsAgentCommandAgy: ("agy の起動コマンド", "agy Launch Command"),
    .settingsHarnessAdapterCommandClaude: (
      "claude の ACP アダプタコマンド", "claude ACP Adapter Command"
    ),
    .settingsHarnessAdapterCommandCodex: (
      "codex の ACP アダプタコマンド", "codex ACP Adapter Command"
    ),
    .settingsHarnessAdapterCommandAgy: (
      "agy の ACP アダプタコマンド", "agy ACP Adapter Command"
    ),
    .settingsJobDefaultApprovalPolicy: (
      "ジョブの承認ポリシーの既定", "Default Job Approval Policy"
    ),
    .settingsJobDefaultInteractionPolicy: (
      "ジョブの確認待ちの扱いの既定", "Default Job Interaction Policy"
    ),
    .settingsJobDefaultInteractionTimeout: (
      "ジョブの確認待ちの上限の既定", "Default Job Interaction Timeout"
    ),
    .settingsBackgroundOpacity: ("背景の不透明度", "Background Opacity"),
    .settingsBackgroundBlur: ("背景のブラー", "Background Blur"),
    .settingsCursorBlink: ("カーソルの点滅", "Cursor Blink"),
    .settingsAgentIcons: ("エージェントアイコン", "Agent Icons"),
    .settingsWorktreeDir: ("worktree の作成場所", "Worktree Location"),
    .settingsNotificationSound: ("通知音", "Notification Sound"),
    .settingsNotificationSoundVolume: ("音量", "Volume"),
    .settingsNotificationSoundEnabled: ("通知音のオン/オフ", "Notification Sound On/Off"),
    .settingsSoundCustomDoneRow: ("完了の音源", "Done Sound File"),
    .settingsSoundCustomWaitingRow: ("入力待ちの音源", "Waiting Sound File"),
    .settingsSoundCustomSameAsDone: ("入力待ちも完了と同じ音", "Waiting Uses the Done Sound"),
    .settingsMenuBarNotificationDuration: ("メニューバー通知の表示時間", "Menu Bar Notification Duration"),
    .settingsScmAutoFetch: ("ソース管理の自動フェッチ", "Source Control Auto Fetch"),
    .settingsSecondsValue: ("%lld秒", "%lld s"),
    .settingsUnset: ("（未設定）", "(unset)"),
    .settingsToggleOn: ("オン", "On"),
    .settingsToggleOff: ("オフ", "Off"),
    .settingsIconsDefault: ("既定", "Default"),
    .settingsIconsCustomOne: ("%lld 状態カスタム", "%lld state customized"),
    .settingsIconsCustomOther: ("%lld 状態カスタム", "%lld states customized"),
    .settingsDefaultFont: ("既定（%@）", "Default (%@)"),

    .soundGlass: ("硝子", "Glass"),
    .soundPulse: ("電紫", "Pulse"),
    .soundWood: ("木肌", "Wood"),
    .soundAir: ("気配", "Air"),
    .soundEmblem: ("紋章", "Emblem"),
    .soundReply: ("返事", "Reply"),
    .soundBounce: ("弾み", "Bounce"),
    .soundArcade: ("遊技", "Arcade"),
    .soundSteel: ("鋼", "Steel"),
    .soundPiano: ("洋琴", "Piano"),
    .soundWhistle: ("口笛", "Whistle"),
    .soundDeep: ("深層", "Deep"),
  ]
}
