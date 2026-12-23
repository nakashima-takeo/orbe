import Foundation

/// エディター面の diff（表示できない理由・畳んだ未変更行の帯）の文言分冊。本体 `L10n.table` が結合する。
extension L10n {
  static let diffTable: [L10nKey: (ja: String, en: String)] = [
    .editorDiffNotText: (
      "バイナリか UTF-8 でないファイルのため、差分を表示できません",
      "Can't show the diff: the file is binary or not UTF-8"
    ),
    .editorDiffSymlink: (
      "シンボリックリンクのため、差分を表示できません", "Can't show the diff: the file is a symbolic link"
    ),
    .editorDiffDirectory: (
      "ディレクトリのため、差分を表示できません", "Can't show the diff: the path is a directory"
    ),
    .editorDiffUnreadable: (
      "ファイルを読み込めないため、差分を表示できません", "Can't show the diff: the file couldn't be read"
    ),
    .editorDiffConflicted: (
      "競合中のため、差分を表示できません", "Can't show the diff: the file has merge conflicts"
    ),
    .editorDiffFailed: (
      "git から版を取得できないため、差分を表示できません",
      "Can't show the diff: git couldn't read the file's versions"
    ),
    .editorDiffNowhereInWorkingTree: (
      "このパスは index にも作業ツリーにもないため、差分を表示できません",
      "Can't show the diff: the path is neither in the index nor in the working tree"
    ),
    .editorDiffNowhereStaged: (
      "このパスは HEAD にも index にもないため、差分を表示できません",
      "Can't show the diff: the path is neither in HEAD nor in the index"
    ),
    .editorDiffNowhereAllChanges: (
      "このパスは HEAD・index・作業ツリーのいずれにもないため、差分を表示できません",
      "Can't show the diff: the path is not in HEAD, the index, or the working tree"
    ),
    .editorDiffNowhereCommit: (
      "このパスはこのコミットにも親コミットにもないため、差分を表示できません",
      "Can't show the diff: the path is neither in this commit nor in its parent"
    ),
    .editorDiffFoldOne: ("未変更の %lld 行を表示", "Show %lld unchanged line"),
    .editorDiffFoldOther: ("未変更の %lld 行を表示", "Show %lld unchanged lines"),
    .editorDiffStepStagedRange: ("HEAD → index", "HEAD → index"),
    .editorDiffStepUnstaged: ("未ステージ", "Unstaged"),
    .editorDiffStepUnstagedRange: ("index → 作業ツリー", "index → working tree"),
    .editorDiffStepReadOnly: ("読み取り専用", "Read-only"),
    .editorDiffStepEditableSide: ("右で編集可", "Editable on right"),
    .editorDiffStepEditableInline: ("編集可", "Editable"),
    .editorDiffSelectionBannerOne: ("行を選択中（%lld 行）", "%lld line selected"),
    .editorDiffSelectionBannerOther: ("行を選択中（%lld 行）", "%lld lines selected"),
    .editorDiffStageSelectedOne: ("選択した %lld 行をステージ", "Stage %lld selected line"),
    .editorDiffStageSelectedOther: ("選択した %lld 行をステージ", "Stage %lld selected lines"),
    .editorDiffUnstageSelectedOne: ("選択した %lld 行をステージ解除", "Unstage %lld selected line"),
    .editorDiffUnstageSelectedOther: ("選択した %lld 行をステージ解除", "Unstage %lld selected lines"),
    .editorDiffDiscardSelectedOne: ("選択した %lld 行を破棄", "Discard %lld selected line"),
    .editorDiffDiscardSelectedOther: ("選択した %lld 行を破棄", "Discard %lld selected lines"),
    .editorDiffClearSelection: ("選択を解除", "Clear selection"),
  ]
}
