import AppKit
import OrbeEditorCore
import os

@MainActor
enum UnsavedGate {
  static func alert(count: Int, language: Language) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = L10n.string(.editorUnsavedTitle, language)
    alert.informativeText = L10n.format(
      count == 1 ? .editorUnsavedMessageOne : .editorUnsavedMessageOther, language, count)
    alert.addButton(withTitle: L10n.string(.editorUnsavedSave, language))
    let discard = alert.addButton(withTitle: L10n.string(.editorUnsavedDiscard, language))
    discard.hasDestructiveAction = true
    alert.addButton(withTitle: L10n.string(.commonCancel, language)).keyEquivalent = "\u{1b}"
    return alert
  }

  static func proceed(
    _ response: NSApplication.ModalResponse, discarding documents: [EditorDocument]
  )
    -> Bool
  {
    switch response {
    case .alertFirstButtonReturn:
      for document in documents {
        do {
          try document.save()
        } catch {
          SystemBeep.ring()
          Log.editor.error(
            """
            save before discard failed: \(Log.errorSummary(error), privacy: .public) \
            (\(String(describing: error), privacy: .private))
            """)
          return false
        }
      }
      return true
    case .alertSecondButtonReturn:
      return true
    default:
      return false
    }
  }

  static func overwriteAlert(language: Language) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = L10n.string(.editorOverwriteTitle, language)
    alert.informativeText = L10n.string(.editorOverwriteMessage, language)
    let confirm = alert.addButton(withTitle: L10n.string(.editorOverwriteConfirm, language))
    confirm.hasDestructiveAction = true
    confirm.keyEquivalent = ""
    alert.addButton(withTitle: L10n.string(.commonCancel, language)).keyEquivalent = "\u{1b}"
    return alert
  }

  static func shouldOverwrite(_ response: NSApplication.ModalResponse) -> Bool {
    response == .alertFirstButtonReturn
  }
}
