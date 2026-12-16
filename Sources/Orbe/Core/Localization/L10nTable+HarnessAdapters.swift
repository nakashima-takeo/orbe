import Foundation

/// ハーネス既定 CLI・ACP アダプタ管理サブパレットの日英辞書。
extension L10n {
  static let harnessAdaptersTable: [L10nKey: (ja: String, en: String)] = [
    // MARK: ハーネスの既定 CLI
    .settingsHarnessDefaultAgentAuto: ("自動", "Auto"),
    .settingsHarnessDefaultAgentAutoRow: (
      "自動（claude › codex › agy）", "Auto (claude › codex › agy)"
    ),
    .settingsHarnessDefaultAgentBreadcrumb: ("‹ ハーネスの既定 CLI", "‹ Harness Default CLI"),

    // MARK: ハーネスの既定モデル
    .settingsHarnessDefaultModelsBreadcrumb: (
      "‹ ハーネスの既定モデル", "‹ Harness Default Models"
    ),
    .settingsHarnessDefaultModelBreadcrumb: ("‹ 既定モデル (%@)", "‹ Default Model (%@)"),
    .settingsHarnessDefaultModelsHintGlobal: (
      "↵/→ 選択   ←/esc 戻る", "↵/→ Select   ←/esc Back"
    ),
    .settingsHarnessDefaultModelsHintWs: (
      "↵/→ 選択   ⌫ 上書き解除   ←/esc 戻る", "↵/→ Select   ⌫ Clear override   ←/esc Back"
    ),
    .settingsHarnessDefaultModelNoAdapter: (
      "このスコープでは %@ アダプタが利用不可のため、ID の事前設定のみ行えます。",
      "%@ adapter is unavailable in this scope; you can still preconfigure a model ID."
    ),

    // MARK: ACP アダプタ 共通・見出し・ヒント
    .harnessAdapterLabel: ("ACP アダプタ", "ACP Adapters"),
    .harnessAdapterBreadcrumb: ("‹ ACP アダプタ", "‹ ACP Adapters"),
    .harnessAdapterDetailBreadcrumb: ("‹ %@ — ACP アダプタ", "‹ %@ — ACP Adapter"),
    .harnessAdapterCmdBreadcrumb: ("‹ %@ — カスタムコマンド", "‹ %@ — Custom Command"),
    .harnessAdapterAppWidePill: ("アプリ全体", "App-wide"),
    .harnessAdapterListSection: ("ACP アダプタ", "ACP Adapters"),
    .harnessAdapterRegistrySection: ("公式 Registry", "Official Registry"),
    .harnessAdapterListHint: (
      "↑↓ 選択   ↵/→ 詳細   ←/esc 戻る", "↑↓ Select   ↵/→ Details   ←/esc Back"
    ),
    .harnessAdapterDetailHint: (
      "↑↓ 選択   ↵ 実行   ⇥ CLI 切替   ←/esc 一覧", "↑↓ Select   ↵ Run   ⇥ Switch CLI   ←/esc List"
    ),
    .harnessAdapterCmdHint: (
      "↵ 保存（空で解除）   ⇥ スコープ切替   esc 戻る",
      "↵ Save (empty resets)   ⇥ Switch scope   esc Back"
    ),

    // MARK: 状態バッジ・要約
    .harnessAdapterBadgeUpdate: ("更新 v%@", "Update v%@"),
    .harnessAdapterBadgeUpToDate: ("最新", "Up to date"),
    .harnessAdapterBadgeCheck: ("要確認", "Attention"),
    .harnessAdapterBadgeMissing: ("未導入", "Not installed"),
    .harnessAdapterSourceCustomWs: ("カスタム（この workspace）", "Custom (this workspace)"),
    .harnessAdapterSourceCustomGlobal: ("カスタム（グローバル）", "Custom (global)"),
    .harnessAdapterSourceManaged: ("管理導入 v%@ (%@)", "Managed v%@ (%@)"),
    .harnessAdapterSourcePath: ("PATH (%@)", "PATH (%@)"),
    .harnessAdapterSourceMissing: ("未導入", "Not installed"),
    .harnessAdapterSourceError: ("異常・要確認", "Error"),
    .harnessAdapterCaptionFormat: ("解決元: %@ · %@", "Source: %@ · %@"),
    .harnessAdapterRegSummaryUnchecked: ("公式 Registry 未確認", "Registry unchecked"),
    .harnessAdapterRegSummaryError: ("公式 Registry 取得エラー", "Registry error"),
    .harnessAdapterRegSummaryUpdate: ("Registry v%@（更新あり）", "Registry v%@ (update)"),
    .harnessAdapterRegSummaryUpToDate: ("Registry v%@（最新）", "Registry v%@ (up to date)"),
    .harnessAdapterRegSummaryAhead: ("Registry v%@（導入版が新しい）", "Registry v%@ (installed newer)"),
    .harnessAdapterRegSummaryAvail: ("Registry v%@", "Registry v%@"),
    .harnessAdapterRegCachedRecheckFail: ("前回取得・再確認失敗", "cached, recheck failed"),

    // MARK: 公式 Registry 確認行
    .harnessAdapterRegCheck: ("公式 Registry を確認", "Check Official Registry"),
    .harnessAdapterRegCheckDetail: (
      "最新版・ワンクリック導入を確認", "Check latest versions & one-click install"
    ),
    .harnessAdapterRegRecheck: ("公式 Registry を再確認", "Recheck Official Registry"),
    .harnessAdapterRegChecking: (
      "公式 Registry を確認中…（↵ でキャンセル）", "Checking Official Registry… (↵ to cancel)"
    ),
    .harnessAdapterRegCheckingDetail: (
      "公式 Registry を確認中…（キャンセル）", "Checking Official Registry… (cancel)"
    ),
    .harnessAdapterCancelling: ("キャンセル中…", "Cancelling…"),

    // MARK: CLI 詳細 操作・通知
    .harnessAdapterSectionActions: ("操作", "Actions"),
    .harnessAdapterSectionBreakdown: ("検出と版の内訳", "Detection & Versions"),
    .harnessAdapterSectionManual: ("手動導入の案内", "Manual Installation"),
    .harnessAdapterActionInstall: ("v%@ を導入", "Install v%@"),
    .harnessAdapterActionRepair: ("v%@ を再導入して修復", "Reinstall v%@ to repair"),
    .harnessAdapterActionUpdate: ("v%@ へ更新", "Update to v%@"),
    .harnessAdapterActionReinstall: ("v%@ を再導入", "Reinstall v%@"),
    .harnessAdapterActionEditCmd: ("カスタムコマンドを編集", "Edit custom command"),
    .harnessAdapterActionUninstall: ("管理導入を削除", "Remove managed adapter"),
    .harnessAdapterActionCancel: ("キャンセル", "Cancel"),
    .harnessAdapterDistMissingTools: ("%@ · 不足: %@", "%@ · Missing: %@"),
    .harnessAdapterUpdateDetail: ("v%@ → v%@", "v%@ → v%@"),
    .harnessAdapterUpdateDistSwitch: (
      "v%@（binary）から v%@（npx）への自動更新には対応していません。管理導入を削除してから再導入してください。",
      "Automatic updates from v%@ (binary) to v%@ (npx) are not supported. "
        + "Remove the managed adapter and reinstall."
    ),
    .harnessAdapterCmdDetailUnset: (
      "未設定（グローバル / この workspace）", "Not set (Global / This workspace)"
    ),
    .harnessAdapterCmdDetailScoped: ("%@（%@）", "%@ (%@)"),
    .harnessAdapterUninstallInUse: (
      "稼働中・終了後に旧世代を回収", "In use; old generation pruned on exit"
    ),
    .harnessAdapterUninstallDetail: ("管理導入先から削除", "Remove from managed directory"),
    .harnessAdapterCopyCmdTitle: ("手動導入コマンドをコピー", "Copy manual install command"),
    .harnessAdapterCopyURLTitle: ("公式ページ URL をコピー", "Copy official page URL"),
    .harnessAdapterCopied: ("コピー済み", "Copied"),
    .harnessAdapterNoticeInstalled: ("v%@ を導入しました", "Installed v%@"),
    .harnessAdapterNoticeInstalledRetry: (
      "v%@ を導入しました・待機中タブへ再接続を開始しました", "Installed v%@ · Retrying waiting tab"
    ),
    .harnessAdapterNoticeUpdated: ("v%@ へ更新しました", "Updated to v%@"),
    .harnessAdapterNoticeUpdatedRetry: (
      "v%@ へ更新しました・待機中タブへ再接続を開始しました", "Updated to v%@ · Retrying waiting tab"
    ),
    .harnessAdapterNoticeUninstalled: (
      "管理導入を削除しました（稼働中セッションがある場合は終了後に旧世代を回収します）",
      "Removed managed adapter (running sessions keep the old generation until exit)"
    ),
    .harnessAdapterNoticeUninstalledRetry: (
      "管理導入を削除しました・待機中タブへ再接続を開始しました（稼働中セッションがある場合は終了後に旧世代を回収します）",
      "Removed managed adapter · Retrying waiting tab (running sessions keep the old generation until exit)"
    ),
    .harnessAdapterNoticeCancelled: ("操作をキャンセルしました", "Operation cancelled"),

    // MARK: 進捗フェーズ
    .harnessAdapterProgPreparing: ("準備中…", "Preparing…"),
    .harnessAdapterProgDlDet: ("ダウンロード中… %@ / %@ (%lld%%)", "Downloading… %@ / %@ (%lld%%)"),
    .harnessAdapterProgDlIndet: ("ダウンロード中… %@", "Downloading… %@"),
    .harnessAdapterProgVerifying: ("SHA-256 を検証中…", "Verifying SHA-256…"),
    .harnessAdapterProgExtractDet: ("展開中… %lld / %lld 項目", "Extracting… %lld / %lld items"),
    .harnessAdapterProgExtractCount: ("展開中… %lld 項目処理済み", "Extracting… %lld items processed"),
    .harnessAdapterProgExtractStart: ("展開中…", "Extracting…"),
    .harnessAdapterProgNpm: ("パッケージを導入中（npm install）…", "Installing package (npm install)…"),
    .harnessAdapterProgActivating: ("配置を切り替え中…", "Activating installation…"),
    .harnessAdapterProgRemoving: ("管理導入を削除中…", "Removing managed adapter…"),

    // MARK: 検出と版の内訳・手動導入案内
    .harnessAdapterRowCustom: ("優先 1 · カスタム", "1. Custom"),
    .harnessAdapterRowManaged: ("優先 2 · 管理導入", "2. Managed"),
    .harnessAdapterRowPath: ("優先 3 · PATH", "3. PATH"),
    .harnessAdapterRowRegistry: ("公式 Registry", "Official Registry"),
    .harnessAdapterBreakdownUnset: ("未設定", "Not set"),
    .harnessAdapterBreakdownMissing: ("未導入", "Not installed"),
    .harnessAdapterBreakdownNotFound: ("未検出", "Not found"),
    .harnessAdapterBreakdownCorrupt: ("破損・異常", "Corrupt or unsafe"),
    .harnessAdapterBreakdownUnchecked: ("未確認", "Not checked"),
    .harnessAdapterBreakdownNodeWarn: ("node 未検出", "node missing"),
    .harnessAdapterBreakdownInUse: ("稼働中", "in use"),
    .harnessAdapterBreakdownAheadNote: (
      "導入済み版は Registry より新しいため更新・ダウングレード対象外です",
      "Installed version is newer than Registry; updates and downgrades are disabled"
    ),
    .harnessAdapterScopeWsOverrideTag: ("この workspace 上書き", "This workspace override"),
    .harnessAdapterRegDetail: ("v%@（%@・%@）", "v%@ (%@ · %@)"),
    .harnessAdapterRegStateUpdate: ("更新あり", "update available"),
    .harnessAdapterRegStateUpToDate: ("最新", "up to date"),
    .harnessAdapterRegStateAhead: ("Registry より新しい", "ahead of Registry"),
    .harnessAdapterRegStateAvailable: ("導入可能", "available"),
    .harnessAdapterManualPathNote: (
      "PATH 上の %@ を自動検出します。カスタムコマンドでも指定できます。",
      "Orbe detects %@ on PATH automatically. You can also configure a custom command."
    ),
    .harnessAdapterManualCodexEnvNote: (
      "codex 起動時は DISABLE_MCP_CONFIG_FILTERING=true を自動付与します。",
      "DISABLE_MCP_CONFIG_FILTERING=true is added automatically when launching codex."
    ),
    .harnessAdapterManualAgyNote: (
      "ローカルの agy CLI（agy acp）を自動検出します。カスタムコマンドでも指定できます。",
      "Orbe detects local agy CLI (agy acp) automatically. You can also configure a custom command."
    ),
    .harnessAdapterManualUncheckedNote: (
      "公式 Registry を確認すると最新版の確認とワンクリック導入を利用できます。",
      "Check Official Registry to inspect the latest version and enable one-click install."
    ),
    .harnessAdapterManualURLNote: ("公式ページ: %@", "Official page: %@"),

    // MARK: カスタムコマンド編集
    .harnessAdapterCmdHeading: ("%@ の ACP アダプタコマンド", "%@ ACP adapter command"),
    .harnessAdapterCmdResetGlobal: ("設定を解除", "Clear command"),
    .harnessAdapterCmdBadgeCleared: ("解除しました", "Cleared"),
    .harnessAdapterCmdPlaceholderGl: (
      "空のまま確定すると自動解決（管理導入 → PATH）に戻ります",
      "Confirm empty to fall back to managed / PATH resolution"
    ),
    .harnessAdapterCmdPreviewTitle: ("解決プレビュー", "Resolution preview"),
    .harnessAdapterCmdPreviewExec: ("実行", "Exec"),
    .harnessAdapterCmdPreviewFallback: ("下位解決", "Fallback"),
    .harnessAdapterCmdPreviewFooter: (
      "既定検出: %@ · /bin/sh で実行（エイリアス・関数は非展開）",
      "Default detection: %@ · Runs via /bin/sh (aliases & functions not expanded)"
    ),
    .harnessAdapterCmdPreviewCodexEnv: (
      "codex 実行時は DISABLE_MCP_CONFIG_FILTERING=true を自動付与",
      "codex automatically receives DISABLE_MCP_CONFIG_FILTERING=true"
    ),
    .harnessAdapterCmdPreviewHiddenWarn: (
      "不可視文字または制御文字が含まれるため、\\u{XXXX} 形式で可視表示しています。",
      "Contains invisible or control characters, shown as \\u{XXXX}."
    ),
    .harnessAdapterCmdPreviewTruncWarn: (
      "先頭 4,096 文字のみを表示しています。未表示の後半を含む全体が実行されます。",
      "Showing only the first 4,096 characters. The full command including trailing content will run."
    ),
    .harnessAdapterCmdWarnCompound: (
      "複合コマンド（; / && / || / | / &）が含まれています。引数は末尾のコマンドにだけ渡されます（このまま保存できます）。",
      "Compound command (; / && / || / | / &) detected. "
        + "Arguments are passed only to the final command (you can still save)."
    ),
  ]
}
