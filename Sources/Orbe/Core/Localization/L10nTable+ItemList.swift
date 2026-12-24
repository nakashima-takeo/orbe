import Foundation

/// エディター面の上のバーの今の項目のボタンと、一覧の器（開いているファイルの一覧・変更ファイルの一覧）と、バーの右下の
/// 置き場の札の文言分冊。本体 `L10n.table` が結合する。
extension L10n {
  static let itemListTable: [L10nKey: (ja: String, en: String)] = [
    .editorBarOpenFiles: ("開いているファイルの一覧", "Open Files"),
    .editorBarChangedFiles: ("変更ファイルの一覧", "Changed Files"),
    .editorBarShowCode: ("コード表示", "Show Code"),
    .editorBarShowRendered: ("整形表示", "Show Rendered"),
    .editorBarOpenInBrowser: ("ブラウザで開く", "Open in Browser"),
    .editorBarSaveAndOpenInBrowser: ("保存してブラウザで開く", "Save and Open in Browser"),
    .editorSvgUnavailableTitle: ("SVG を表示できません", "Can’t Show SVG"),
    .editorSvgUnavailableLead: (
      "コード表示で内容を確認できます", "Use Show Code to check the contents"
    ),
    .editorRenderedLoadRemoteImage: ("外部の画像を読み込む（%@）", "Load Remote Image (%@)"),
    .editorItemUnsaved: ("未保存", "Unsaved"),
    .editorItemDiskChanged: ("ディスク上で変更されています", "Changed on Disk"),
    .editorItemListSwitch: ("切替", "Switch"),
    .editorItemListDetail: ("詳細", "Details"),
    .editorItemListRun: ("実行", "Run"),
    .editorItemListBack: ("戻る", "Back"),
    .editorItemListClose: ("閉じる", "Close"),
    .editorItemListOpen: ("開く", "Open"),
    .editorOpenFilesTitle: ("開いているファイル", "Open Files"),
    .editorOpenFilesCurrent: ("現在", "Current"),
    .editorOpenFilesPreview: ("プレビュー", "Preview"),
    .editorOpenFilesKeepOpen: ("開いたままにする", "Keep Open"),
    .editorOpenFilesCloseFile: ("ファイルを閉じる", "Close File"),
    .editorDockCardClose: ("閉じる", "Close"),
  ]
}
