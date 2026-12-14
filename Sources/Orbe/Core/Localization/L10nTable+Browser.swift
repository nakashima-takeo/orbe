import Foundation

/// 内蔵ブラウザの文言分冊。本体 `L10n.table` が結合する。
extension L10n {
  static let browserTable: [L10nKey: (ja: String, en: String)] = [
    .browserBarToggleSidebar: ("サイドバーを開閉 (⌘S)", "Toggle Sidebar (⌘S)"),
    .browserBarBack: ("戻る", "Back"),
    .browserBarForward: ("進む", "Forward"),
    .browserBarReload: ("再読込 (⌘R)", "Reload (⌘R)"),
    .browserBarStop: ("読み込みを停止", "Stop loading"),
    .browserBarURLPlaceholder: ("URL または検索語を入力…", "Enter URL or search…"),
    .browserBarSwitchToFull: ("全面表示へ切替", "Switch to Full View"),
    .browserBarSwitchToSheet: ("右シートへ切替", "Switch to Right Sheet"),
    .browserResizeTooltip: (
      "ドラッグで幅変更（左端で全面吸着・右端で閉じる）／ダブルクリックで全面切替",
      "Drag to resize (left edge snaps full, right edge closes) · Double-click to toggle full"
    ),
    .browserSnapFull: ("全面に吸着", "Snap to Full"),
    .browserSnapClose: ("離すと閉じる", "Release to Close"),
    .browserPeekShowTerminal: ("端末を表示", "Show Terminal"),
    .browserPeekShowHarness: ("ハーネスを表示", "Show Harness"),
    .browserPeekShowEditor: ("エディターを表示", "Show Editor"),
    .browserPeekShowBoard: ("ボードを表示", "Show Board"),
    .browserPeekShowWindow: ("ウィンドウを表示", "Show Window"),
    .browserDefaultSpacePersonal: ("個人", "Personal"),
    .browserDefaultSpaceWork: ("仕事", "Work"),
    .browserDefaultSpaceResearch: ("調査", "Research"),
    .browserSidebarLocalTag: ("ローカル", "Local"),
    .browserSidebarLocalFallback: ("ローカル", "Local"),
    .browserSidebarProfileTooltip: ("プロファイルと MCP 公開設定", "Profile and MCP visibility"),
    .browserSidebarSectionLive: ("LIVE", "LIVE"),
    .browserSidebarLiveAutoCount: ("AUTO · %lld", "AUTO · %lld"),
    .browserSidebarLiveStopped: ("停止", "Stopped"),
    .browserSidebarLiveRemoveTooltip: ("一覧から削除", "Remove from list"),
    .browserSidebarSectionPinned: ("PINNED", "PINNED"),
    .browserSidebarSectionToday: ("TODAY", "TODAY"),
    .browserSidebarClearToday: ("クリア", "Clear"),
    .browserSidebarClearTodayTooltip: ("TODAY タブを一括整理", "Clear TODAY tabs"),
    .browserSidebarNewTab: ("新しいタブ", "New Tab"),
    .browserSidebarCloseTabTooltip: ("タブを閉じる", "Close tab"),
    .browserSidebarAddSpaceTooltip: ("自由スペースを追加", "Add space"),
    .browserSidebarLocalTooltip: ("ローカルスペース（%@）", "Local space (%@)"),
    .browserSidebarLocalTooltipLive: (
      "ローカルスペース（%@・稼働中 %lld 件）", "Local space (%@ · %lld live)"
    ),
    .browserSidebarSpaceTooltip: ("%@（%@）", "%@ (%@)"),
    .browserMenuPin: ("ピン留めする (PINNED)", "Pin tab (PINNED)"),
    .browserMenuAddFavorite: ("お気に入りに追加 (Favorites)", "Add to Favorites"),
    .browserMenuUnpin: ("ピン留めを外す (TODAY へ戻す)", "Unpin (move to TODAY)"),
    .browserMenuMoveToPinned: ("PINNED へ移す", "Move to PINNED"),
    .browserMenuMoveToToday: ("TODAY へ戻す", "Move to TODAY"),
    .browserMenuCloseTab: ("タブを閉じる", "Close Tab"),
    .browserMenuEditSpace: ("スペースを編集…", "Edit Space…"),
    .browserMenuDeleteSpace: ("スペースを削除…", "Delete Space…"),
    .browserMenuLiveOpen: ("開く", "Open"),
    .browserMenuLiveOpenExternal: (
      "既定外部ブラウザで開く", "Open in Default External Browser"
    ),
    .browserMenuLiveClose: (
      "閉じる（自動表示しない）", "Close (Do Not Auto-Open)"
    ),
    .browserMenuLiveRemove: ("一覧から削除", "Remove from List"),
    .browserProfileHeading: ("%@ プロファイル", "%@ Profile"),
    .browserProfileCookieNote: (
      "プロファイルごとに Cookie と保存データを分離", "Isolates cookies and storage per profile"
    ),
    .browserProfileMCPAllowed: ("MCP 連携時の読み取りを許可", "Allow MCP read access"),
    .browserProfileMCPBlocked: ("MCP から非公開（遮断）", "Private from MCP (blocked)"),
    .browserProfileMCPAllowedNote: (
      "エージェント連携時の読み取り許可対象",
      "Marked readable for agent MCP integration"
    ),
    .browserProfileMCPBlockedNote: (
      "エージェント連携時の読み取りを遮断", "Marked private to block agent MCP reads"
    ),
    .browserProfileSectionSpace: ("このスペースのプロファイル", "Profile for this space"),
    .browserProfileCreateAction: ("新しいプロファイルを作成…", "Create new profile…"),
    .browserProfileEditTooltip: ("プロファイルを編集", "Edit profile"),
    .browserProfileCreateTitle: ("新しいプロファイル", "New Profile"),
    .browserProfileEditTitle: ("プロファイルを編集", "Edit Profile"),
    .browserProfileNameLabel: ("名前", "Name"),
    .browserProfileNamePlaceholder: ("プロファイル名", "Profile name"),
    .browserProfileColorLabel: ("色", "Color"),
    .browserProfileDeleteAction: ("このプロファイルを削除…", "Delete this profile…"),
    .browserProfileDeleteTitle: ("プロファイルを削除", "Delete Profile"),
    .browserProfileDeleteMessage: (
      "「%@」を削除します。このプロファイルの Cookie と保存データは破棄されます。",
      "Delete \"%@\"? Cookies and storage for this profile will be removed."
    ),
    .browserProfileReassignLabel: ("付け替え先プロファイル", "Reassign spaces to"),
    .browserProfileReassignMCPExposeWarning: (
      "非公開プロファイルのスペースが MCP 公開設定のプロファイルへ移行します。",
      "Spaces from this private profile will move to a public MCP profile."
    ),
    .browserSpaceCreateTitle: ("新しいスペース", "New Space"),
    .browserSpaceEditTitle: ("スペースを編集", "Edit Space"),
    .browserSpaceNameLabel: ("名前", "Name"),
    .browserSpaceNamePlaceholder: ("スペース名", "Space name"),
    .browserSpaceIconLabel: ("アイコン", "Icon"),
    .browserSpaceProfileLabel: ("プロファイル", "Profile"),
    .browserSpaceDeleteAction: ("スペースを削除…", "Delete space…"),
    .browserSpaceDeleteTitle: ("スペースを削除", "Delete Space"),
    .browserSpaceDeleteMessageOne: (
      "「%@」と配下の %lld 件のタブを削除します。",
      "Delete \"%@\" and its %lld tab?"
    ),
    .browserSpaceDeleteMessageOther: (
      "「%@」と配下の %lld 件のタブを削除します。",
      "Delete \"%@\" and its %lld tabs?"
    ),
    .browserActionSave: ("保存", "Save"),
    .browserActionCreate: ("作成", "Create"),
    .browserActionCancel: ("キャンセル", "Cancel"),
    .browserActionDelete: ("削除する", "Delete"),
    .browserActionBack: ("戻る", "Back"),
    .browserNewTabTitle: ("新しいタブ", "New Tab"),
    .browserNewTabQuickAccess: ("クイックアクセス", "Quick Access"),
    .browserNewTabRecentlyClosed: ("最近閉じたタブ", "Recently Closed"),
    .browserBarConsole: ("Console / Network (⌘⌥I)", "Console / Network (⌘⌥I)"),
    .browserBarMore: ("ページ操作", "Page Actions"),
    .browserMoreZoomLabel: ("表示倍率", "Zoom"),
    .browserMoreZoomOutTooltip: ("縮小 (⌘-)", "Zoom Out (⌘-)"),
    .browserMoreZoomResetTooltip: ("100% へ戻す (⌘0)", "Reset to 100% (⌘0)"),
    .browserMoreZoomInTooltip: ("拡大 (⌘+)", "Zoom In (⌘+)"),
    .browserMoreCopyURL: ("URL をコピー", "Copy URL"),
    .browserMoreFindInPage: ("ページ内を検索", "Find in Page"),
    .browserMorePin: ("ピン留めする", "Pin Tab"),
    .browserMoreUnpin: ("ピン留めを外す", "Unpin Tab"),
    .browserMoreAlreadyFavorite: ("お気に入りに登録済み", "In Favorites"),
    .browserMorePrint: ("印刷 / PDF で保存", "Print / Save as PDF"),
    .browserMoreSiteSection: ("このサイトの設定", "Site Settings"),
    .browserMoreClearSiteData: ("このサイトのデータを消去", "Clear Site Data"),
    .browserMoreClearSiteDataNote: (
      "このホストの Cookie・同ドメインのストレージ", "Host cookies & domain storage"
    ),
    .browserMoreAlwaysExternal: ("常に外部ブラウザで開く", "Always Open in External Browser"),
    .browserMoreAlwaysExternalOnNamed: (
      "次回から %@ へ自動転送", "Auto-open in %@ next time"
    ),
    .browserMoreAlwaysExternalOnGeneric: (
      "次回から外部ブラウザへ自動転送", "Auto-open in external browser next time"
    ),
    .browserMoreAlwaysExternalOff: ("Orbe 内で開く（既定）", "Open in Orbe (default)"),
    .browserMoreOpenInNamedBrowser: ("%@ で開く", "Open in %@"),
    .browserMoreOpenInExternalBrowser: ("外部ブラウザで開く", "Open in External Browser"),
    .browserMoreDownloads: ("ダウンロード", "Downloads"),
    .browserMoreSettings: ("設定…", "Settings…"),
    .browserHandoffBadge: ("外部ブラウザへ転送 · %@", "External Handoff · %@"),
    .browserHandoffTitleOpenedNamed: ("%@ で開きました", "Opened in %@"),
    .browserHandoffTitleOpenedGeneric: ("外部ブラウザで開きました", "Opened in External Browser"),
    .browserHandoffTitleWaitingNamed: (
      "このサイトは %@ で開く設定です", "This site is set to open in %@"
    ),
    .browserHandoffTitleWaitingGeneric: (
      "このサイトは外部ブラウザで開く設定です",
      "This site is set to open in an external browser"
    ),
    .browserHandoffTitleDisabled: (
      "このドメインの自動転送をオフにしました",
      "Automatic handoff turned off for this domain"
    ),
    .browserHandoffDescOpenedOn: (
      "このドメインは常に外部ブラウザで開く設定になっています。",
      "This domain is set to always open in your external browser."
    ),
    .browserHandoffDescOpenedOff: (
      "このドメインの自動転送をオフにしました。",
      "Automatic handoff is now off for this domain."
    ),
    .browserHandoffDescWaitingNamed: (
      "自動では開かずに待機しています。%@ で開くか、今回だけ Orbe 内で開けます。",
      "Waiting without opening automatically. Open in %@, or open in Orbe this time."
    ),
    .browserHandoffDescWaitingGeneric: (
      "自動では開かずに待機しています。外部ブラウザで開くか、今回だけ Orbe 内で開けます。",
      "Waiting without opening automatically. Open in your external browser, or open in Orbe this time."
    ),
    .browserHandoffDescDisabled: (
      "次回から Orbe 内で開きます。下のボタンから今すぐこのページを開けます。",
      "Future visits will open in Orbe. Use the button below to open this page now."
    ),
    .browserHandoffRuleSubtitle: ("ドメイン単位の自動転送ルール", "Domain auto-handoff rule"),
    .browserHandoffOpenInAppOnce: ("今回だけ Orbe 内で開く", "Open in Orbe This Time"),
    .browserHandoffOpenInApp: ("Orbe 内で開く", "Open in Orbe"),
    .browserHandoffReturnToPage: ("元のページに戻る", "Return to Previous Page"),
    .browserFindPlaceholder: ("ページ内を検索…", "Find in page…"),
    .browserFindNoMatch: ("一致なし", "No matches"),
    .browserFindPreviousTooltip: ("前の一致 (⇧⏎)", "Previous match (⇧⏎)"),
    .browserFindNextTooltip: ("次の一致 (⏎)", "Next match (⏎)"),
    .browserFindCloseTooltip: ("閉じる (Esc)", "Close (Esc)"),
    .browserConsoleTabConsole: ("Console", "Console"),
    .browserConsoleTabNetwork: ("Network", "Network"),
    .browserConsoleFilterAll: ("すべて", "All"),
    .browserConsoleFilterErrors: ("エラー", "Errors"),
    .browserConsoleFilterWarnings: ("警告", "Warnings"),
    .browserConsoleClearTooltip: ("ログを消去", "Clear logs"),
    .browserConsoleInspector: ("Safari Inspector", "Safari Inspector"),
    .browserConsoleCloseTooltip: ("ドロワーを閉じる (⌘⌥I)", "Close drawer (⌘⌥I)"),
    .browserConsoleEmpty: ("ログはありません", "No console messages"),
    .browserNetworkEmpty: ("通信履歴はありません", "No network requests"),
    .browserConsoleEvalPlaceholder: ("JS を評価…", "Evaluate JavaScript…"),
    .browserConsoleMCPAllowed: (
      "MCP 設定: 公開プロファイル", "MCP setting: Public profile"
    ),
    .browserConsoleMCPBlocked: (
      "MCP 設定: 非公開プロファイル", "MCP setting: Private profile"
    ),
    .browserNetworkAborted: ("中断", "aborted"),
    .browserDownloadsTitle: ("ダウンロード", "Downloads"),
    .browserDownloadsEmpty: (
      "このセッションのダウンロードはありません", "No downloads in this session"
    ),
    .browserDownloadsClearCompleted: ("完了済みを消去", "Clear Completed"),
    .browserDownloadsOpenFolder: ("保存先フォルダを開く", "Open Downloads Folder"),
    .browserDownloadsRevealTooltip: ("Finder で表示", "Show in Finder"),
    .browserDownloadsCancelTooltip: ("ダウンロードをキャンセル", "Cancel download"),
    .browserDownloadsStateCompleted: ("完了", "Completed"),
    .browserDownloadsStateCancelled: ("キャンセル済み", "Cancelled"),
    .browserDownloadsStateFailed: ("失敗", "Failed"),
    .browserDownloadsCardMore: ("ほか %lld 件", "+%lld more"),
    .browserDialogTitleAlert: ("%@ からのメッセージ", "Message from %@"),
    .browserDialogTitleAlertGeneric: ("このページからのメッセージ", "Message from this page"),
    .browserDialogTitleConfirm: ("%@ からの確認", "Confirmation from %@"),
    .browserDialogTitleConfirmGeneric: ("このページからの確認", "Confirmation from this page"),
    .browserDialogTitlePrompt: ("%@ からの入力要求", "Prompt from %@"),
    .browserDialogTitlePromptGeneric: ("このページからの入力要求", "Input requested by this page"),
    .browserDialogSuppress: (
      "このページの追加ダイアログを抑止", "Prevent additional dialogs from this page"
    ),
    .browserDialogOK: ("OK", "OK"),
    .browserToastCopiedURL: ("URL をコピーしました", "Copied clean URL"),
    .browserToastPinned: ("タブをピン留めしました", "Pinned tab"),
    .browserToastUnpinned: ("ピン留めを外しました", "Unpinned tab"),
    .browserToastClearedSiteData: (
      "%@ のサイトデータを消去しました", "Cleared site data for %@"
    ),
    .browserToastOpenedExternalNamed: ("%@ で開きました", "Opened in %@"),
    .browserToastOpenedExternal: ("外部ブラウザで開きました", "Opened in external browser"),
    .browserToastAlwaysExternalEnabledNamed: (
      "%@ は次回から %@ で開きます", "%@ will open in %@ next time"
    ),
    .browserToastAlwaysExternalEnabledGeneric: (
      "%@ は次回から外部ブラウザで開きます",
      "%@ will open in your external browser next time"
    ),
    .browserToastAlwaysExternalDisabled: (
      "%@ の自動転送をオフにしました", "Turned off automatic handoff for %@"
    ),
    .browserToastInspectorGuide: (
      "Safari の「開発」メニューから接続できます", "Connect from Safari's Develop menu"
    ),
    .browserToastDownloadStarted: ("ダウンロードを開始しました: %@", "Download started: %@"),
    .browserToastDownloadCompleted: ("ダウンロードが完了しました: %@", "Download completed: %@"),
    .browserToastDownloadFailed: ("ダウンロードに失敗しました: %@", "Download failed: %@"),
  ]
}
