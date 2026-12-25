import Foundation

@MainActor
enum ScmDiscardGate {
  static func needsConfirmation(_ files: [ScmChanges.File]) -> Bool {
    files.contains { !$0.discardMovesToTrash || $0.row.originalPath != nil }
  }

  static func content(_ files: [ScmChanges.File]) -> GitDiscardContent {
    GitDiscardContent(
      rows: files.map(\.row), trashed: Set(files.filter(\.discardMovesToTrash).map(\.path)))
  }

  static func confirmation(_ files: [ScmChanges.File], language: Language) -> EditorConfirmContent {
    let title =
      files.count == 1
      ? L10n.format(
        .editorScmDiscardTitleOne, language, (files[0].path as NSString).lastPathComponent)
      : L10n.format(.editorScmDiscardTitleOther, language, files.count)
    let trashed = files.filter(\.discardMovesToTrash).count
    let restore = L10n.string(.editorScmDiscardMessage, language)
    let message =
      trashed > 0
      ? L10n.format(
        .editorScmDiscardMessageWithTrash, language, restore,
        L10n.format(
          trashed == 1 ? .editorScmDiscardToTrashOne : .editorScmDiscardToTrashOther, language,
          trashed))
      : restore
    return EditorConfirmContent(
      title: title, message: message,
      confirmTitle: L10n.string(.editorScmDiscardConfirm, language),
      label: L10n.string(.editorScmDiscard, language))
  }

  static func partialConfirmation(
    path: String, lineCount: Int, trashesFile: Bool, language: Language
  ) -> EditorConfirmContent {
    let fileName = (path as NSString).lastPathComponent
    let titleKey: L10nKey =
      lineCount == 1 ? .editorScmDiscardPartialTitleOne : .editorScmDiscardPartialTitleOther
    let messageKey: L10nKey =
      trashesFile ? .editorScmDiscardPartialTrashMessage : .editorScmDiscardPartialMessage
    return EditorConfirmContent(
      title: L10n.format(titleKey, language, fileName, lineCount),
      message: L10n.string(messageKey, language),
      confirmTitle: L10n.string(.editorScmDiscardConfirm, language),
      label: L10n.string(.editorScmDiscard, language))
  }
}
