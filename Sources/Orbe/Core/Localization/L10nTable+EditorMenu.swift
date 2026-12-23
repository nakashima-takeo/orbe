import Foundation

/// エディター面の右クリックのメニューの文言分冊。本体 `L10n.table` が結合する。
extension L10n {
  static let editorMenuTable: [L10nKey: (ja: String, en: String)] = [
    .editorMenuFindInFile: ("ファイル内を検索", "Find in File"),
    .editorMenuFindInProject: ("プロジェクト全体を検索", "Search the Whole Project"),
    .editorMenuSelectAllOccurrences: ("同じ文字列をすべて選択", "Select All Occurrences"),
    .editorMenuEnterReferenceInTerminal: ("端末に参照を入力", "Insert Reference in Terminal"),
    .editorMenuCopyPathWithLine: ("パスと行番号をコピー", "Copy Path and Line Number"),
    .editorMenuOpenDiff: ("差分を開く", "Open Diff"),
    .editorMenuRevealInFinder: ("Finder に表示", "Reveal in Finder"),
    .editorMenuOpenInNewTab: ("新しいタブで開く", "Open in New Tab"),
    .editorMenuCopyPath: ("パスをコピー", "Copy Path"),
    .editorMenuCopyRelativePath: ("相対パスをコピー", "Copy Relative Path"),
    .editorMenuCloseOthers: ("ほかのファイルを閉じる", "Close Other Files"),
    .editorMenuCloseAll: ("すべてのファイルを閉じる", "Close All Files"),
    .editorMenuCopyMatchedLine: ("一致した行をコピー", "Copy Matching Line"),
    .editorMenuRename: ("名前を変更", "Rename"),
    .editorMenuMoveToTrash: ("ゴミ箱に入れる", "Move to Trash"),
    .editorMenuOpenFile: ("ファイルを開く", "Open File"),
    .editorMenuAddToGitignore: (".gitignore に追加", "Add to .gitignore"),
    .editorMenuCopyHash: ("ハッシュをコピー", "Copy Hash"),
    .editorMenuCopyMessage: ("メッセージをコピー", "Copy Message"),
    .editorMenuCopyBranchName: ("ブランチ名をコピー", "Copy Branch Name"),
  ]
}
