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
    .editorDiffFoldOne: ("未変更の %lld 行を表示", "Show %lld unchanged line"),
    .editorDiffFoldOther: ("未変更の %lld 行を表示", "Show %lld unchanged lines"),
    .editorDiffStepStagedRange: ("HEAD → index", "HEAD → index"),
    .editorDiffStepUnstaged: ("未ステージ", "Unstaged"),
    .editorDiffStepUnstagedRange: ("index → 作業ツリー", "index → working tree"),
    .editorDiffStepReadOnly: ("読み取り専用", "Read-only"),
    .editorDiffStepEditableSide: ("右で編集可", "Editable on right"),
    .editorDiffStepEditableInline: ("編集可", "Editable"),
  ]
}
